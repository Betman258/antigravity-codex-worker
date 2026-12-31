[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$SpecFile,
    [Parameter(Mandatory = $true)][string]$SummaryFile,
    [string]$WorkDir = "",
    [ValidateSet("read-only", "workspace-write", "danger-full-access")][string]$Sandbox = "read-only",
    [string]$Model = "",
    [string]$ReasoningEffort = "",
    [string]$SessionId = "",
    [switch]$ResumeLast,
    [switch]$SkipGitCheck,
    [string[]]$Image = @(),
    [string]$LogFile = "",
    [string]$DiffFile = "",
    [switch]$StreamOutput
)

$ErrorActionPreference = "Stop"
if (Test-Path Variable:PSNativeCommandUseErrorActionPreference) { $PSNativeCommandUseErrorActionPreference = $false }

$utf8NoBom = [System.Text.UTF8Encoding]::new($false)
$OutputEncoding = $utf8NoBom
[Console]::InputEncoding = $utf8NoBom
[Console]::OutputEncoding = $utf8NoBom

function Resolve-CallerPath([string]$Path) {
    if ([System.IO.Path]::IsPathRooted($Path)) { return [System.IO.Path]::GetFullPath($Path) }
    return [System.IO.Path]::GetFullPath((Join-Path $PWD.ProviderPath $Path))
}

function Get-CompanionPath([string]$Base, [string]$Ext) {
    if ($Base -match '-summary\.md$') { return ($Base -replace '-summary\.md$', $Ext) }
    if ($Base -match '\.md$') { return ($Base -replace '\.md$', $Ext) }
    return ($Base + $Ext)
}

function Invoke-GitRaw([string]$Dir, [string[]]$GitArgs, [string]$GitDir = "", [switch]$LiteralPathspecs) {
    $psi = [System.Diagnostics.ProcessStartInfo]::new("git")
    $psi.WorkingDirectory = $Dir
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.StandardOutputEncoding = $utf8NoBom
    $psi.StandardErrorEncoding = $utf8NoBom
    if ($GitDir) {
        [void]$psi.ArgumentList.Add("--git-dir=$GitDir")
        [void]$psi.ArgumentList.Add("--work-tree=$Dir")
    } else {
        [void]$psi.ArgumentList.Add("-C")
        [void]$psi.ArgumentList.Add($Dir)
    }
    [void]$psi.ArgumentList.Add("-c")
    [void]$psi.ArgumentList.Add("core.quotepath=false")
    if ($LiteralPathspecs) { [void]$psi.ArgumentList.Add("--literal-pathspecs") }
    foreach ($a in $GitArgs) { [void]$psi.ArgumentList.Add($a) }
    $p = [System.Diagnostics.Process]::Start($psi)
    $errTask = $p.StandardError.ReadToEndAsync()
    $out = $p.StandardOutput.ReadToEnd()
    $p.WaitForExit()
    $err = $errTask.GetAwaiter().GetResult()
    return @{ Code = $p.ExitCode; Out = $out; Err = $err }
}

function Get-TreeSnapshot([string]$Root, [string]$TmpDir, [int64]$MaxBytes = 1048576, [string]$GitDir = "") {
    $id = [System.Guid]::NewGuid().ToString("N")
    $tmpIdx = Join-Path $TmpDir "codex-snap-$id.idx"
    $psFile = Join-Path $TmpDir "codex-snap-$id.paths"
    $hadIdx = Test-Path Env:GIT_INDEX_FILE; $prevIdx = $env:GIT_INDEX_FILE
    $skippedLarge = 0
    try {
        if (-not $GitDir) {
            $idxRes = Invoke-GitRaw $Root @("rev-parse", "--path-format=absolute", "--git-path", "index")
            if ($idxRes.Code -eq 0 -and -not [string]::IsNullOrWhiteSpace($idxRes.Out)) {
                $realIdx = ($idxRes.Out -split "`r?`n")[0].Trim()
                if (Test-Path -LiteralPath $realIdx -PathType Leaf) { [System.IO.File]::Copy($realIdx, $tmpIdx, $true) }
            }
        }
        $env:GIT_INDEX_FILE = $tmpIdx
        if (-not $GitDir) {
            $addU = Invoke-GitRaw $Root @("add", "-u", "--")
            if ($addU.Code -ne 0) { return @{ Sha = $null; Err = $addU.Err; SkippedLarge = 0 } }
        }

        $u = Invoke-GitRaw $Root @("ls-files", "--others", "--exclude-standard", "-z") $GitDir
        if ($u.Code -ne 0) { return @{ Sha = $null; Err = $u.Err; SkippedLarge = 0 } }
        if ($u.Out) {
            $ms = [System.IO.MemoryStream]::new()
            try {
                foreach ($rel in ($u.Out -split "`0")) {
                    if (-not $rel) { continue }
                    if ($rel -match '(^|/)\.codex-tasks(/|$)') { continue }
                    $full = Join-Path $Root ($rel -replace '/', [System.IO.Path]::DirectorySeparatorChar)
                    if ([System.IO.File]::Exists($full)) {
                        $len = ([System.IO.FileInfo]::new($full)).Length
                        if ($len -le $MaxBytes) {
                            $b = $utf8NoBom.GetBytes($rel); $ms.Write($b, 0, $b.Length); $ms.WriteByte(0)
                        } else {
                            $skippedLarge++
                        }
                    }
                }
                if ($ms.Length -gt 0) {
                    [System.IO.File]::WriteAllBytes($psFile, $ms.ToArray())
                    $addNew = Invoke-GitRaw $Root @("add", "--pathspec-from-file=$psFile", "--pathspec-file-nul") $GitDir -LiteralPathspecs
                    if ($addNew.Code -ne 0) { return @{ Sha = $null; Err = $addNew.Err; SkippedLarge = $skippedLarge } }
                }
            } finally { $ms.Dispose() }
        }

        $w = Invoke-GitRaw $Root @("write-tree") $GitDir
        if ($w.Code -eq 0 -and -not [string]::IsNullOrWhiteSpace($w.Out)) {
            return @{ Sha = $w.Out.Trim(); Err = ""; SkippedLarge = $skippedLarge }
        }
        return @{ Sha = $null; Err = $w.Err; SkippedLarge = $skippedLarge }
    } catch {
        return @{ Sha = $null; Err = $_.Exception.Message; SkippedLarge = $skippedLarge }
    } finally {
        if ($hadIdx) { $env:GIT_INDEX_FILE = $prevIdx } else { Remove-Item Env:GIT_INDEX_FILE -ErrorAction SilentlyContinue }
        Remove-Item -LiteralPath $tmpIdx, $psFile -Force -ErrorAction SilentlyContinue
    }
}

# 0. Validate mutually exclusive resume flags
if ($ResumeLast -and $SessionId) {
    [Console]::Error.WriteLine("[CODEX-WORKER] Use either -SessionId or -ResumeLast, not both.")
    exit 2
}
$isResume = [bool]($ResumeLast -or $SessionId)

# 1. Resolve Codex CLI (honor CODEX_BIN override, otherwise PATH)
$codexExe = if ($env:CODEX_BIN -and (Test-Path -LiteralPath $env:CODEX_BIN -PathType Leaf)) {
    $env:CODEX_BIN
} else {
    (Get-Command codex -ErrorAction SilentlyContinue | Select-Object -First 1).Source
}
if (-not $codexExe) {
    [Console]::Error.WriteLine("[CODEX-WORKER] Could not locate 'codex' in PATH (or CODEX_BIN).")
    exit 127
}

# 2. Validate & resolve paths relative to caller's PowerShell cwd
$WorkDir     = Resolve-CallerPath $(if ($WorkDir) { $WorkDir } else { $PWD.ProviderPath })
$SpecFile    = Resolve-CallerPath $SpecFile
$SummaryFile = Resolve-CallerPath $SummaryFile
$LogFile     = Resolve-CallerPath $(if ($LogFile) { $LogFile } else { Get-CompanionPath $SummaryFile ".log" })
$DiffFile    = Resolve-CallerPath $(if ($DiffFile) { $DiffFile } else { Get-CompanionPath $SummaryFile ".patch" })
if (-not (Test-Path -LiteralPath $WorkDir -PathType Container)) { [Console]::Error.WriteLine("[CODEX-WORKER] WorkDir not found: $WorkDir"); exit 2 }
if (-not (Test-Path -LiteralPath $SpecFile -PathType Leaf))     { [Console]::Error.WriteLine("[CODEX-WORKER] SpecFile not found: $SpecFile"); exit 2 }

$outPaths = @($SummaryFile, $LogFile, $DiffFile)
$seenOut = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
foreach ($p in $outPaths) {
    if ($p.Equals($SpecFile, [System.StringComparison]::OrdinalIgnoreCase)) {
        [Console]::Error.WriteLine("[CODEX-WORKER] Output path collides with SpecFile: $p")
        exit 2
    }
    if (-not $seenOut.Add($p)) {
        [Console]::Error.WriteLine("[CODEX-WORKER] Output paths must be distinct: $p")
        exit 2
    }
}

$specContent = Get-Content -LiteralPath $SpecFile -Raw -Encoding UTF8
if ([string]::IsNullOrWhiteSpace($specContent)) { [Console]::Error.WriteLine("[CODEX-WORKER] SpecFile is empty: $SpecFile"); exit 2 }

$summaryDir = Split-Path -Parent $SummaryFile
foreach ($outPath in $outPaths) {
    $d = Split-Path -Parent $outPath
    if ($d -and -not (Test-Path -LiteralPath $d)) { New-Item -ItemType Directory -Path $d -Force | Out-Null }
    if (Test-Path -LiteralPath $outPath) { Remove-Item -LiteralPath $outPath -Force }
}

# 3. Pre-run snapshot (never modifies real repo's .git/info/exclude; non-Git uses temp bare --git-dir)
$gitRoot = $null; $tmpGitDir = ""; $snapRoot = $null; $beforeSnap = $null; $snapWarn = ""
$hasGit = [bool](Get-Command git -ErrorAction SilentlyContinue)
if ($hasGit) {
    $inTree = Invoke-GitRaw $WorkDir @("rev-parse", "--is-inside-work-tree")
    if ($inTree.Code -eq 0 -and $inTree.Out.Trim() -eq "true") {
        $top = Invoke-GitRaw $WorkDir @("rev-parse", "--show-toplevel")
        if ($top.Code -eq 0 -and -not [string]::IsNullOrWhiteSpace($top.Out)) {
            $gitRoot = [System.IO.Path]::GetFullPath($top.Out.Trim())
        }
    }
}

$exitCode = 0
try {
    if ($Sandbox -ne "read-only") {
        if (-not $hasGit) {
            $snapWarn = "git not found in PATH; diff unavailable"
        } elseif ($gitRoot) {
            $snapRoot = $gitRoot
            $beforeSnap = Get-TreeSnapshot $snapRoot $summaryDir
            if (-not $beforeSnap.Sha) { $snapWarn = "pre-run snapshot failed: $($beforeSnap.Err.Trim())" }
        } else {
            $tmpGitDir = Join-Path ([System.IO.Path]::GetTempPath()) ("codex-nogit-" + [System.Guid]::NewGuid().ToString("N"))
            New-Item -ItemType Directory -Path $tmpGitDir -Force | Out-Null
            $initRes = Invoke-GitRaw $WorkDir @("init", "--bare", $tmpGitDir)
            if ($initRes.Code -eq 0) {
                $tmpExclDir = Join-Path $tmpGitDir "info"
                New-Item -ItemType Directory -Path $tmpExclDir -Force | Out-Null
                Set-Content -LiteralPath (Join-Path $tmpExclDir "exclude") -Value ".codex-tasks/`n" -Encoding UTF8
                $snapRoot = $WorkDir
                $beforeSnap = Get-TreeSnapshot $snapRoot $summaryDir 1048576 $tmpGitDir
                if (-not $beforeSnap.Sha) { $snapWarn = "pre-run snapshot failed: $($beforeSnap.Err.Trim())" }
            } else {
                $snapWarn = "temp git init failed: $($initRes.Err.Trim())"
                Remove-Item -LiteralPath $tmpGitDir -Recurse -Force -ErrorAction SilentlyContinue
                $tmpGitDir = ""
            }
        }
    }

    # 4. Build args & run Codex (offloading stdout/stderr to LogFile)
    $codexArgs = @("exec", "--cd", $WorkDir, "--sandbox", $Sandbox, "--color", "never")
    if ($SkipGitCheck)    { $codexArgs += "--skip-git-repo-check" }
    if ($Model)           { $codexArgs += @("--model", $Model) }
    if ($ReasoningEffort) { $codexArgs += @("-c", "model_reasoning_effort=`"$ReasoningEffort`"") }
    foreach ($img in $Image) { if ($img) { $codexArgs += @("--image", (Resolve-CallerPath $img)) } }
    $codexArgs += @("--output-last-message", $SummaryFile)
    if ($SessionId) {
        $codexArgs += @("resume", $SessionId, "-")
    } elseif ($ResumeLast) {
        $codexArgs += @("resume", "--last", "-")
    } else {
        $codexArgs += "-"
    }

    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    Push-Location -LiteralPath $WorkDir
    try {
        $prevEap = $ErrorActionPreference; $ErrorActionPreference = "Continue"
        try {
            $stream = $specContent | & $codexExe @codexArgs 2>&1 | ForEach-Object { "$_" }
            if ($StreamOutput) {
                $stream | Tee-Object -FilePath $LogFile
            } else {
                $stream | Out-File -LiteralPath $LogFile -Encoding utf8
            }
            $exitCode = $LASTEXITCODE
        } finally { $ErrorActionPreference = $prevEap }
    } finally { Pop-Location; $sw.Stop() }

    $sec = [int][Math]::Round($sw.Elapsed.TotalSeconds)

    # 5. Concise receipt + delta patch (runs on both OK and FAILED write runs)
    $sessionIdOut = $SessionId
    if (-not $sessionIdOut -and (Test-Path -LiteralPath $LogFile -PathType Leaf)) {
        foreach ($line in (Get-Content -LiteralPath $LogFile -TotalCount 80 -Encoding UTF8 -ErrorAction SilentlyContinue)) {
            if ($line -match '^\s*session id:\s*([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})\s*$') {
                $sessionIdOut = $Matches[1]
                break
            }
        }
    }

    if ($exitCode -ne 0) {
        Write-Host "[CODEX-WORKER] Status  : FAILED (exit $exitCode, ${sec}s)"
    } else {
        Write-Host "[CODEX-WORKER] Status  : OK (exit 0, ${sec}s)"
    }
    Write-Host "[CODEX-WORKER] WorkDir : $WorkDir"
    Write-Host "[CODEX-WORKER] Sandbox : $Sandbox | Resume: $isResume | Session: $(if ($sessionIdOut) { $sessionIdOut } else { '(unknown)' }) | Model: $(if ($Model) { $Model } else { '(config)' }) | Effort: $(if ($ReasoningEffort) { $ReasoningEffort } else { '(config)' })"
    Write-Host "[CODEX-WORKER] Log     : $LogFile"
    if ($exitCode -eq 0) {
        Write-Host "[CODEX-WORKER] Summary : $(if (Test-Path -LiteralPath $SummaryFile -PathType Leaf) { $SummaryFile } else { "(warning: not created at $SummaryFile)" })"
    }

    if ($snapWarn) {
        Write-Host "[CODEX-WORKER] Diff    : (warning: $snapWarn)"
    } elseif ($beforeSnap -and $beforeSnap.Sha -and $snapRoot) {
        $afterSnap = Get-TreeSnapshot $snapRoot $summaryDir 1048576 $tmpGitDir
        $maxSkipped = [Math]::Max($beforeSnap.SkippedLarge, $afterSnap.SkippedLarge)
        if (-not $afterSnap.Sha) {
            Write-Host "[CODEX-WORKER] Diff    : (warning: post-run snapshot failed: $($afterSnap.Err.Trim()))"
        } elseif ($afterSnap.Sha -eq $beforeSnap.Sha) {
            $skipNote = if ($maxSkipped -gt 0) { " (skipped $maxSkipped file(s) > 1 MiB)" } else { "" }
            Write-Host "[CODEX-WORKER] Diff    : (no workspace changes)$skipNote"
        } else {
            $diffRes = Invoke-GitRaw $snapRoot @("diff", "--no-ext-diff", "--no-color", "--binary", "--output=$DiffFile", $beforeSnap.Sha, $afterSnap.Sha) $tmpGitDir
            if ($diffRes.Code -ne 0) {
                Write-Host "[CODEX-WORKER] Diff    : (warning: diff failed: $($diffRes.Err.Trim()))"
            } else {
                $statRes = Invoke-GitRaw $snapRoot @("diff", "--no-ext-diff", "--no-color", "--stat=100,80", $beforeSnap.Sha, $afterSnap.Sha) $tmpGitDir
                $stat = $statRes.Out.TrimEnd("`r", "`n")
                $statLines = if ($stat) { @($stat -split "`r?`n") } else { @() }
                $skipNote = if ($maxSkipped -gt 0) { "; skipped $maxSkipped file(s) > 1 MiB" } else { "" }
                Write-Host "[CODEX-WORKER] Diff    : $DiffFile ($(if ($statLines.Count) { $statLines[-1].Trim() } else { 'changes recorded' })$skipNote)"
                if ($statLines.Count -gt 0) {
                    Write-Host "--- Net Delta vs Pre-Run Snapshot ---"
                    if ($statLines.Count -gt 41) {
                        $statLines[0..39] | ForEach-Object { Write-Host $_ }
                        Write-Host " ... ($($statLines.Count - 41) more files; see $DiffFile)"
                        Write-Host $statLines[-1]
                    } else { $statLines | ForEach-Object { Write-Host $_ } }
                }
            }
        }
    }

    if ($exitCode -ne 0 -and (Test-Path -LiteralPath $LogFile -PathType Leaf)) {
        Write-Host "--- Last 40 Lines of Log ---"
        Get-Content -LiteralPath $LogFile -Tail 40 -Encoding UTF8
    }
} finally {
    if ($tmpGitDir -and (Test-Path -LiteralPath $tmpGitDir)) {
        Remove-Item -LiteralPath $tmpGitDir -Recurse -Force -ErrorAction SilentlyContinue
    }
}
exit $exitCode

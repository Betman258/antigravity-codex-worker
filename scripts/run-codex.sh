#!/usr/bin/env bash
set -euo pipefail

SPEC_FILE=""; SUMMARY_FILE=""; WORK_DIR="$(pwd)"; SANDBOX="read-only"
MODEL=""; REASONING_EFFORT=""
SESSION_ID=""; RESUME_LAST=0; SKIP_GIT_CHECK=0; IMAGES=(); LOG_FILE=""; DIFF_FILE=""; STREAM_OUTPUT=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --spec-file)        SPEC_FILE="$2"; shift 2 ;;
    --summary-file)     SUMMARY_FILE="$2"; shift 2 ;;
    --work-dir)         WORK_DIR="$2"; shift 2 ;;
    --sandbox)          SANDBOX="$2"; shift 2 ;;
    --model)            MODEL="$2"; shift 2 ;;
    --reasoning-effort) REASONING_EFFORT="$2"; shift 2 ;;
    --session-id)       SESSION_ID="$2"; shift 2 ;;
    --resume-last)      RESUME_LAST=1; shift ;;
    --skip-git-check)   SKIP_GIT_CHECK=1; shift ;;
    --image)            IMAGES+=("$2"); shift 2 ;;
    --log-file)         LOG_FILE="$2"; shift 2 ;;
    --diff-file)        DIFF_FILE="$2"; shift 2 ;;
    --stream-output)    STREAM_OUTPUT=1; shift ;;
    *) echo "[CODEX-WORKER] Unknown option: $1" >&2; exit 2 ;;
  esac
done

[[ -n "$SPEC_FILE" && -n "$SUMMARY_FILE" ]] || { echo "[CODEX-WORKER] --spec-file and --summary-file are required." >&2; exit 2; }
[[ -n "$SESSION_ID" && "$RESUME_LAST" -eq 1 ]] && { echo "[CODEX-WORKER] Use either --session-id or --resume-last, not both." >&2; exit 2; }
IS_RESUME=0
[[ -n "$SESSION_ID" || "$RESUME_LAST" -eq 1 ]] && IS_RESUME=1

abs_path() {
  case "$1" in
    /*) printf '%s' "$1" ;;
    *)  printf '%s/%s' "$(pwd)" "$1" ;;
  esac
}

companion_path() {
  case "$1" in
    *-summary.md) printf '%s%s' "${1%-summary.md}" "$2" ;;
    *.md)         printf '%s%s' "${1%.md}" "$2" ;;
    *)            printf '%s%s' "$1" "$2" ;;
  esac
}

# Snapshot working tree into a temporary index without touching HEAD, staging, or real info/exclude.
# Writes "<sha> <skipped_large>" to stdout; prints stderr on failure.
snapshot_tree() {
  local root="$1" tmp_dir="$2" max_bytes="${3:-1048576}" git_dir="${4:-}"
  local idx="$tmp_dir/codex-snap-$$-$RANDOM.idx" real_idx sha="" eligible=() rel full sz skipped=0
  local -a gargs
  if [[ -n "$git_dir" ]]; then gargs=(--git-dir="$git_dir" --work-tree="$root"); else gargs=(-C "$root"); fi
  rm -f "$idx"
  if [[ -z "$git_dir" ]]; then
    real_idx="$(git -C "$root" rev-parse --path-format=absolute --git-path index 2>/dev/null || true)"
    [[ -n "$real_idx" && -f "$real_idx" ]] && cp "$real_idx" "$idx"
    GIT_INDEX_FILE="$idx" git "${gargs[@]}" add -u -- >/dev/null || { rm -f "$idx"; return 1; }
  fi

  while IFS= read -r -d '' rel; do
    [[ -z "$rel" ]] && continue
    case "$rel" in .codex-tasks|.codex-tasks/*|*/.codex-tasks|*/.codex-tasks/*) continue ;; esac
    full="$root/$rel"
    if [[ -L "$full" ]]; then
      eligible+=("$rel")
    elif [[ -f "$full" ]]; then
      sz="$(wc -c < "$full" 2>/dev/null | tr -d '[:space:]' || echo 0)"
      if [[ "$sz" =~ ^[0-9]+$ ]] && (( sz <= max_bytes )); then
        eligible+=("$rel")
      else
        skipped=$(( skipped + 1 ))
      fi
    fi
  done < <( (cd "$root" && git "${gargs[@]}" -c core.quotepath=false ls-files --others --exclude-standard -z) || true )

  if (( ${#eligible[@]} > 0 )); then
    (cd "$root" && printf '%s\0' "${eligible[@]}" | GIT_INDEX_FILE="$idx" xargs -0 git "${gargs[@]}" --literal-pathspecs add -- >/dev/null) || { rm -f "$idx"; return 1; }
  fi
  sha="$(GIT_INDEX_FILE="$idx" git "${gargs[@]}" write-tree)" || { rm -f "$idx"; return 1; }
  rm -f "$idx"
  printf '%s %s' "$sha" "$skipped"
}

CODEX_BIN="${CODEX_BIN:-$(command -v codex || true)}"
[[ -n "$CODEX_BIN" && -x "$CODEX_BIN" ]] || { echo "[CODEX-WORKER] Could not locate 'codex' in PATH (or CODEX_BIN)." >&2; exit 127; }

WORK_DIR="$(abs_path "$WORK_DIR")"
SPEC_FILE="$(abs_path "$SPEC_FILE")"
SUMMARY_FILE="$(abs_path "$SUMMARY_FILE")"
[[ -d "$WORK_DIR" ]]  || { echo "[CODEX-WORKER] WorkDir not found: $WORK_DIR" >&2; exit 2; }
[[ -s "$SPEC_FILE" ]] || { echo "[CODEX-WORKER] SpecFile missing or empty: $SPEC_FILE" >&2; exit 2; }

[[ -z "$LOG_FILE" ]]  && LOG_FILE="$(companion_path "$SUMMARY_FILE" ".log")"
[[ -z "$DIFF_FILE" ]] && DIFF_FILE="$(companion_path "$SUMMARY_FILE" ".patch")"
LOG_FILE="$(abs_path "$LOG_FILE")"
DIFF_FILE="$(abs_path "$DIFF_FILE")"

for p in "$SUMMARY_FILE" "$LOG_FILE" "$DIFF_FILE"; do
  [[ "$p" == "$SPEC_FILE" ]] && { echo "[CODEX-WORKER] Output path collides with SpecFile: $p" >&2; exit 2; }
done
if [[ "$SUMMARY_FILE" == "$LOG_FILE" || "$SUMMARY_FILE" == "$DIFF_FILE" || "$LOG_FILE" == "$DIFF_FILE" ]]; then
  echo "[CODEX-WORKER] Output paths must be distinct." >&2; exit 2
fi

SUMMARY_DIR="$(dirname "$SUMMARY_FILE")"
mkdir -p "$SUMMARY_DIR" "$(dirname "$LOG_FILE")" "$(dirname "$DIFF_FILE")"
rm -f "$SUMMARY_FILE" "$LOG_FILE" "$DIFF_FILE"

GIT_ROOT=""; TMP_GIT_DIR=""; SNAP_ROOT=""; BEFORE_TREE=""; BEFORE_SKIP=0; SNAP_WARN=""
trap '[[ -n "$TMP_GIT_DIR" ]] && rm -rf "$TMP_GIT_DIR"' EXIT

if [[ "$SANDBOX" != "read-only" ]]; then
  if ! command -v git >/dev/null 2>&1; then
    SNAP_WARN="git not found in PATH; diff unavailable"
  elif [[ "$(git -C "$WORK_DIR" rev-parse --is-inside-work-tree 2>/dev/null || true)" == "true" ]]; then
    GIT_ROOT="$(git -C "$WORK_DIR" rev-parse --show-toplevel 2>/dev/null || true)"
    SNAP_ROOT="$GIT_ROOT"
    if SNAP_OUT="$(snapshot_tree "$SNAP_ROOT" "$SUMMARY_DIR")"; then
      read -r BEFORE_TREE BEFORE_SKIP <<< "$SNAP_OUT"
    else
      SNAP_WARN="pre-run snapshot failed"
    fi
  else
    TMP_GIT_DIR="${TMPDIR:-/tmp}/codex-nogit-$$-$RANDOM"
    if git init --bare "$TMP_GIT_DIR" >/dev/null 2>&1; then
      mkdir -p "$TMP_GIT_DIR/info"
      printf ".codex-tasks/\n" > "$TMP_GIT_DIR/info/exclude"
      SNAP_ROOT="$WORK_DIR"
      if SNAP_OUT="$(snapshot_tree "$SNAP_ROOT" "$SUMMARY_DIR" 1048576 "$TMP_GIT_DIR")"; then
        read -r BEFORE_TREE BEFORE_SKIP <<< "$SNAP_OUT"
      else
        SNAP_WARN="pre-run snapshot failed"
      fi
    else
      rm -rf "$TMP_GIT_DIR"; TMP_GIT_DIR=""
      SNAP_WARN="temp git init failed"
    fi
  fi
fi

ARGS=("exec" "--cd" "$WORK_DIR" "--sandbox" "$SANDBOX" "--color" "never")
[[ "$SKIP_GIT_CHECK" -eq 1 ]] && ARGS+=("--skip-git-repo-check")
[[ -n "$MODEL" ]]             && ARGS+=("--model" "$MODEL")
[[ -n "$REASONING_EFFORT" ]]  && ARGS+=("-c" "model_reasoning_effort=\"$REASONING_EFFORT\"")
for img in "${IMAGES[@]}"; do ARGS+=("--image" "$(abs_path "$img")"); done
ARGS+=("--output-last-message" "$SUMMARY_FILE")
if [[ -n "$SESSION_ID" ]]; then
  ARGS+=("resume" "$SESSION_ID" "-")
elif [[ "$RESUME_LAST" -eq 1 ]]; then
  ARGS+=("resume" "--last" "-")
else
  ARGS+=("-")
fi

START_TS="$(date +%s)"; EXIT_CODE=0
set +e
if [[ "$STREAM_OUTPUT" -eq 1 ]]; then
  (cd "$WORK_DIR" && "$CODEX_BIN" "${ARGS[@]}" < "$SPEC_FILE") 2>&1 | tee "$LOG_FILE"
  EXIT_CODE="${PIPESTATUS[0]}"
else
  (cd "$WORK_DIR" && "$CODEX_BIN" "${ARGS[@]}" < "$SPEC_FILE") > "$LOG_FILE" 2>&1
  EXIT_CODE=$?
fi
set -e
ELAPSED=$(( $(date +%s) - START_TS ))

SESSION_OUT="$SESSION_ID"
if [[ -z "$SESSION_OUT" && -f "$LOG_FILE" ]]; then
  SESSION_OUT="$(head -n 80 "$LOG_FILE" | sed -nE 's/^[[:space:]]*session id:[[:space:]]*([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})[[:space:]]*$/\1/p' | head -n 1 || true)"
fi

if [[ "$EXIT_CODE" -ne 0 ]]; then
  echo "[CODEX-WORKER] Status  : FAILED (exit $EXIT_CODE, ${ELAPSED}s)"
else
  echo "[CODEX-WORKER] Status  : OK (exit 0, ${ELAPSED}s)"
fi
echo "[CODEX-WORKER] WorkDir : $WORK_DIR"
echo "[CODEX-WORKER] Sandbox : $SANDBOX | Resume: $IS_RESUME | Session: ${SESSION_OUT:-(unknown)} | Model: ${MODEL:-(config)} | Effort: ${REASONING_EFFORT:-(config)}"
echo "[CODEX-WORKER] Log     : $LOG_FILE"
if [[ "$EXIT_CODE" -eq 0 ]]; then
  [[ -f "$SUMMARY_FILE" ]] && echo "[CODEX-WORKER] Summary : $SUMMARY_FILE" || echo "[CODEX-WORKER] Summary : (warning: not created at $SUMMARY_FILE)"
fi

if [[ -n "$SNAP_WARN" ]]; then
  echo "[CODEX-WORKER] Diff    : (warning: $SNAP_WARN)"
elif [[ -n "$BEFORE_TREE" && -n "$SNAP_ROOT" ]]; then
  if [[ -n "$TMP_GIT_DIR" ]]; then DIFF_GARGS=(--git-dir="$TMP_GIT_DIR" --work-tree="$SNAP_ROOT"); else DIFF_GARGS=(-C "$SNAP_ROOT"); fi
  if ! AFTER_OUT="$(snapshot_tree "$SNAP_ROOT" "$SUMMARY_DIR" 1048576 "$TMP_GIT_DIR")"; then
    echo "[CODEX-WORKER] Diff    : (warning: post-run snapshot failed; inspect files)"
  else
    read -r AFTER_TREE AFTER_SKIP <<< "$AFTER_OUT"
    MAX_SKIP=$(( BEFORE_SKIP > AFTER_SKIP ? BEFORE_SKIP : AFTER_SKIP ))
    SKIP_NOTE=""
    (( MAX_SKIP > 0 )) && SKIP_NOTE="; skipped $MAX_SKIP file(s) > 1 MiB"
    if [[ "$AFTER_TREE" == "$BEFORE_TREE" ]]; then
      echo "[CODEX-WORKER] Diff    : (no workspace changes)${SKIP_NOTE}"
    elif ! git "${DIFF_GARGS[@]}" -c core.quotepath=false diff --no-ext-diff --no-color --binary --output="$DIFF_FILE" "$BEFORE_TREE" "$AFTER_TREE"; then
      echo "[CODEX-WORKER] Diff    : (warning: failed to generate $DIFF_FILE)"
    else
      STAT_OUT="$(git "${DIFF_GARGS[@]}" -c core.quotepath=false diff --no-ext-diff --no-color --stat=100,80 "$BEFORE_TREE" "$AFTER_TREE" 2>/dev/null || true)"
      STAT_SUM="$(printf '%s\n' "$STAT_OUT" | tail -n 1 | sed 's/^[[:space:]]*//')"
      echo "[CODEX-WORKER] Diff    : $DIFF_FILE (${STAT_SUM:-changes recorded}${SKIP_NOTE})"
      if [[ -n "$STAT_OUT" ]]; then
        echo "--- Net Delta vs Pre-Run Snapshot ---"
        NLINES="$(printf '%s\n' "$STAT_OUT" | wc -l | tr -d '[:space:]')"
        if (( NLINES > 41 )); then
          printf '%s\n' "$STAT_OUT" | head -n 40
          echo " ... ($((NLINES - 41)) more files; see $DIFF_FILE)"
          printf '%s\n' "$STAT_OUT" | tail -n 1
        else
          printf '%s\n' "$STAT_OUT"
        fi
      fi
    fi
  fi
fi

if [[ "$EXIT_CODE" -ne 0 && -f "$LOG_FILE" ]]; then
  echo "--- Last 40 Lines of Log ---"
  tail -n 40 "$LOG_FILE"
fi
exit "$EXIT_CODE"

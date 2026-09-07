#!/usr/bin/env bash
set -u

# Keep the two long-running OMP panes on the requested model.  This is
# intentionally a tmux watchdog rather than a repository advisor: WATCHDOG.yml
# is read-only and cannot change an interactive session's model.

readonly model_selector="gpt-6-astra"
readonly interval_seconds="${ASTRA_WATCHDOG_INTERVAL:-15}"
readonly miss_limit="${ASTRA_WATCHDOG_MISS_LIMIT:-2}"
readonly log_file="${ASTRA_WATCHDOG_LOG:-/tmp/mito-astra-watchdog.log}"
readonly lock_dir="${ASTRA_WATCHDOG_LOCK:-/tmp/mito-astra-watchdog.lock}"

targets=("0:1" "0:2")

if ! command -v tmux >/dev/null 2>&1; then

  exit 127
fi

if ! mkdir "$lock_dir" 2>/dev/null; then

  exit 0
fi

cleanup() {

  rmdir "$lock_dir" 2>/dev/null || true
}
trap cleanup EXIT HUP INT TERM

log() {

  printf '%s %s\n' "$(date -Is)" "$*" >>"$log_file"
}

declare -A misses
for target in "${targets[@]}"; do

  misses["$target"]=0
done

log "started; targets=${targets[*]} model=$model_selector interval=${interval_seconds}s"

while :; do

  for target in "${targets[@]}"; do

    if ! tmux has-session -t "$target" 2>/dev/null; then

      misses["$target"]=0
      continue
    fi

    # The status line is included in capture-pane output and is the only
    # session state needed here.  Do not log pane contents.
    pane_snapshot="$(tmux capture-pane -p -t "$target" -S -12 2>/dev/null || true)"
    if grep -Eiq 'GPT-6-Astra|gpt-6-astra' <<<"$pane_snapshot"; then

      misses["$target"]=0
      continue
    fi

    misses["$target"]=$((misses["$target"] + 1))
    if (( misses["$target"] < miss_limit )); then

      continue
    fi

    # Send the direct slash command as literal text, then submit it.  OMP
    # accepts the provider/model selector and applies it to the active session.
    tmux send-keys -t "$target" -l -- "/model $model_selector"
    tmux send-keys -t "$target" Enter
    log "requested model repair for $target after ${misses[$target]} misses"
    misses["$target"]=0
  done

  sleep "$interval_seconds"
done

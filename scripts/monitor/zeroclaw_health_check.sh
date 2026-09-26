#!/usr/bin/env bash
# ZeroClaw health: service state, restart count growth and the zeroclaw doctors.
# Problems become one de-duplicated Alert; the job fails only if the checker breaks.
set -euo pipefail

# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
pilab_init zeroclaw-health
require_cmds zeroclaw systemctl

restarts_file="$PILAB_STATE_DIR/zeroclaw-restarts"
prev_restarts="$(cat "$restarts_file" 2>/dev/null || echo 0)"
[[ "$prev_restarts" =~ ^[0-9]+$ ]] || prev_restarts=0

active_state="$(systemctl --user is-active zeroclaw.service 2>/dev/null || true)"
restarts="$(systemctl --user show zeroclaw.service -p NRestarts --value 2>/dev/null || echo 0)"
[[ "$restarts" =~ ^[0-9]+$ ]] || restarts=0
doctor_out="$(zeroclaw doctor 2>&1 || true)"
channel_out="$(zeroclaw channel doctor 2>&1 || true)"

issues=()
[[ "$active_state" == active ]] || issues+=("zeroclaw.service is not active (state=$active_state)")
((restarts <= prev_restarts)) || issues+=("zeroclaw.service restarted ($prev_restarts -> $restarts)")

# Known soft warnings from the doctor are ignored; any other ❌ line is a failure.
if printf '%s\n' "$doctor_out" | grep '❌' |
  grep -Evq 'scheduler unhealthy \(ok=true|channel:telegram stale \(ok=true'; then
  issues+=("zeroclaw doctor reported hard failures")
fi
printf '%s\n' "$channel_out" | grep -Eq 'Telegram[[:space:]]+healthy' ||
  issues+=("zeroclaw channel doctor: Telegram not healthy")

summary="$(printf '%s\n' "$channel_out" | grep -Eo '[0-9]+ unhealthy, [0-9]+ timed out' | tail -n 1 || true)"
if [[ -n "$summary" ]]; then
  read -r unhealthy _ timed_out _ <<<"${summary//,/}"
  ((unhealthy == 0)) || issues+=("channel doctor reports $unhealthy unhealthy channels")
  ((timed_out == 0)) || issues+=("channel doctor reports $timed_out timed out channels")
fi

echo "$restarts" >"$restarts_file"

report_issues zeroclaw-health "pi-lab zeroclaw alert" "warning,robot" "ZeroClaw health problems" "${issues[@]}"

#!/usr/bin/env bash
# Container health across EVERY container on the host, including ones this repo
# doesn't manage (e.g. other projects' stacks): crash loops, unhealthy
# healthchecks, OOM kills and crashed exits. A clean stop (`docker stop`, exit
# 0/137/143) is not a problem. Problems become one de-duplicated Alert; the job
# fails only if the checker breaks.
#
# PI_LAB_HEALTH_IGNORE="name ..."  containers to leave out (e.g. one you keep stopped)
set -euo pipefail

# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
pilab_init container-health
require_cmds docker

ignore=" ${PI_LAB_HEALTH_IGNORE:-} "
restarts_file="$PILAB_STATE_DIR/container-restarts"
declare -A prev=()
if [[ -f "$restarts_file" ]]; then
  while read -r name count; do prev[$name]="$count"; done <"$restarts_file"
fi

mapfile -t ids < <(docker ps -aq)
rows=""
((${#ids[@]} == 0)) || rows="$(docker inspect --format \
  '{{.Name}}|{{.State.Status}}|{{.State.ExitCode}}|{{.State.OOMKilled}}|{{.RestartCount}}|{{if .State.Health}}{{.State.Health.Status}}{{end}}' \
  "${ids[@]}")"

issues=()
counts=""
while IFS='|' read -r name status exit_code oom restarts health; do
  [[ -n "$name" ]] || continue
  name="${name#/}"
  counts+="$name $restarts"$'\n'
  [[ "$ignore" == *" $name "* ]] && continue
  case "$status" in
    restarting) issues+=("$name is crash-looping (restarting)") ;;
    dead) issues+=("$name is dead") ;;
    exited)
      if [[ "$oom" == true ]]; then
        issues+=("$name was killed for running out of memory")
      elif [[ ! " 0 137 143 " == *" $exit_code "* ]]; then
        issues+=("$name exited with code $exit_code")
      fi
      ;;
  esac
  [[ "$health" != unhealthy ]] || issues+=("$name is unhealthy")
  if [[ -n "${prev[$name]:-}" ]] && ((restarts > prev[$name])); then
    issues+=("$name restarted (${prev[$name]} -> $restarts)")
  fi
done <<<"$rows"
printf '%s' "$counts" >"$restarts_file"

report_issues container-health "pi-lab container alert" "warning,whale" "Container problems" "${issues[@]}"

#!/usr/bin/env bash
# Install the pi-lab Jobs as systemd --user timers. Safe to re-run.
#
#   scripts/install_automation.sh             # groups auto-detected
#   PI_LAB_JOB_GROUPS="core mastodon" scripts/install_automation.sh
#
# Renders the two template units, copies one timer per job, enables the timers of
# the selected groups and disables the rest. Groups (see scripts/systemd/jobs.conf):
#   core      always
#   mastodon  when MASTODON_LOCAL_DOMAIN is set to a real domain
#   zeroclaw  when the zeroclaw CLI is installed
set -euo pipefail

# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"
pilab_init install-automation

UNIT_SRC_DIR="$REPO_DIR/scripts/systemd"
UNIT_DST_DIR="${SYSTEMD_USER_DIR:-$HOME/.config/systemd/user}"
# Jobs that existed once and must be switched off on hosts that still have them.
RETIRED_JOBS=(mastodon-weekly-report)

detect_groups() {
  local groups="core"
  mastodon_enabled && groups+=" mastodon"
  if command -v zeroclaw >/dev/null 2>&1 || [[ -x "$HOME/.cargo/bin/zeroclaw" ]]; then
    groups+=" zeroclaw"
  fi
  echo "$groups"
}

wanted_groups=" ${PI_LAB_JOB_GROUPS:-$(detect_groups)} "

# job<TAB>group for every row of the job table.
mapfile -t rows < <(job_rows | awk '{print $1 "\t" $2 "\t" $3}')
((${#rows[@]} > 0)) || die "no jobs in scripts/systemd/jobs.conf"

# The table and the timers must describe the same set of jobs.
for row in "${rows[@]}"; do
  IFS=$'\t' read -r job _ script <<<"$row"
  [[ -f "$UNIT_SRC_DIR/$job.timer" ]] || die "job $job has no timer: scripts/systemd/$job.timer"
  [[ -f "$REPO_DIR/scripts/$script" ]] || die "job $job points at a missing script: $script"
done
for timer in "$UNIT_SRC_DIR"/*.timer; do
  job="$(basename "$timer" .timer)"
  printf '%s\n' "${rows[@]}" | cut -f1 | grep -qx "$job" || die "timer $job.timer has no row in jobs.conf"
done

mkdir -p "$UNIT_DST_DIR"
for template in "pi-lab-job@.service" "pi-lab-job-failed@.service"; do
  render_unit "$UNIT_SRC_DIR/$template" "$UNIT_DST_DIR/$template"
done

enable=()
disable=()
for row in "${rows[@]}"; do
  IFS=$'\t' read -r job group _ <<<"$row"
  # Units from before the Job runner shared the timer's name; the template replaces them.
  rm -f "$UNIT_DST_DIR/$job.service"
  cp "$UNIT_SRC_DIR/$job.timer" "$UNIT_DST_DIR/$job.timer"
  if [[ "$wanted_groups" == *" $group "* ]]; then
    enable+=("$job.timer")
  else
    disable+=("$job.timer")
  fi
done

for job in "${RETIRED_JOBS[@]}"; do
  if [[ -f "$UNIT_DST_DIR/$job.timer" ]]; then
    systemctl --user disable --now "$job.timer" >/dev/null 2>&1 || true
    rm -f "$UNIT_DST_DIR/$job.timer" "$UNIT_DST_DIR/$job.service"
    log "retired $job"
  fi
done

systemctl --user daemon-reload
if ((${#disable[@]} > 0)); then
  systemctl --user disable --now "${disable[@]}" >/dev/null 2>&1 || true
fi
systemctl --user enable --now "${enable[@]}"

# User timers only run while the user has a session unless lingering is on.
me="$(id -un)"
if [[ "$(loginctl show-user "$me" -p Linger --value 2>/dev/null || true)" != yes ]]; then
  loginctl enable-linger "$me" 2>/dev/null || sudo -n loginctl enable-linger "$me" 2>/dev/null ||
    warn "could not enable lingering; run: sudo loginctl enable-linger $me (timers stop when you log out otherwise)"
fi

log "groups:${wanted_groups% }"
log "enabled ${#enable[@]} timers, disabled ${#disable[@]}"
systemctl --user list-timers --all --no-pager | grep -F -f <(printf '%s\n' "${enable[@]}") || true

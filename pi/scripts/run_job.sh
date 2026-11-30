#!/usr/bin/env bash
# Job runner: runs one Job from scripts/systemd/jobs.conf under that job's lock.
# Invoked by pi-lab-job@<job>.service; runnable by hand for debugging:
#   scripts/run_job.sh appdata-backup
# A job's non-zero exit fails the unit, which triggers pi-lab-job-failed@<job>.
set -euo pipefail

# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

job="${1:?usage: run_job.sh <job>}"
pilab_init "$job"

line="$(job_rows | awk -v j="$job" '$1 == j')"
[[ -n "$line" ]] || die "unknown job: $job (not in scripts/systemd/jobs.conf)"
read -r -a fields <<<"$line"
script="$REPO_DIR/scripts/${fields[2]}"
[[ -f "$script" ]] || die "job $job points at a missing script: ${fields[2]}"

with_lock "job-$job" bash "$script" "${fields[@]:3}"
# Re-arm the failure alert so the next failure after a recovery is reported at once.
alert_clear "job-$job"

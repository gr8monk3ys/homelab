#!/usr/bin/env bash
# OnFailure handler (pi-lab-job-failed@<job>.service): one Alert per failing job,
# repeated at most every PI_LAB_ALERT_REPEAT_SECONDS while it keeps failing.
set -euo pipefail

# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"

job="${1:?usage: notify_job_failure.sh <job>}"
pilab_init "job-failed"

host="$(host_short)"
alert_once "job-$job" "pi-lab job failed: $job" high "warning,gear" \
  "Job $job failed on $host.
Logs: journalctl --user -u pi-lab-job@$job.service -n 50
Re-run: systemctl --user start pi-lab-job@$job.service"

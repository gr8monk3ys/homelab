#!/usr/bin/env bats
# Job runner (scripts/run_job.sh), the job table and scripts/install_automation.sh.

load helpers

setup() {
  pilab_test_setup
  export SYSTEMD_USER_DIR="$BATS_TEST_TMPDIR/units"
  export USER="${USER:-tester}"
  # Stand-in repo holding a copy of scripts/; tests replace job scripts with stubs.
  mkdir -p "$REPO_DIR/scripts"
  cp -r "$REPO_ROOT/scripts/." "$REPO_DIR/scripts/"
}

stub_job_script() { # <path under scripts/> <body>
  mkdir -p "$(dirname "$REPO_DIR/scripts/$1")"
  printf '#!/usr/bin/env bash\n%s\n' "$2" >"$REPO_DIR/scripts/$1"
}

@test "every job has a timer, an existing script and uses the template unit" {
  while read -r job group script _; do
    [[ -z "$job" || "$job" == \#* ]] && continue
    [ -f "$REPO_ROOT/scripts/systemd/$job.timer" ]
    [ -f "$REPO_ROOT/scripts/$script" ]
    [[ "$group" =~ ^(core|mastodon|zeroclaw)$ ]]
    grep -qx "Unit=pi-lab-job@$job.service" "$REPO_ROOT/scripts/systemd/$job.timer"
  done <"$REPO_ROOT/scripts/systemd/jobs.conf"
}

@test "every timer has a row in the job table" {
  for timer in "$REPO_ROOT"/scripts/systemd/*.timer; do
    job="$(basename "$timer" .timer)"
    grep -qE "^${job}[[:space:]]" "$REPO_ROOT/scripts/systemd/jobs.conf"
  done
}

@test "run_job runs the job's script with its arguments" {
  stub_job_script backup/restore_drill.sh 'echo "drill $*"'
  run bash "$REPO_DIR/scripts/run_job.sh" pi-restore-drill
  [ "$status" -eq 0 ]
  [ "$output" = "drill secrets" ]
}

@test "run_job propagates a failing job's exit status" {
  stub_job_script backup/appdata_backup.sh 'exit 7'
  run bash "$REPO_DIR/scripts/run_job.sh" appdata-backup
  [ "$status" -eq 7 ]
}

@test "run_job rejects unknown jobs" {
  run bash "$REPO_DIR/scripts/run_job.sh" nope
  [ "$status" -eq 1 ]
  [[ "$output" == *"unknown job: nope"* ]]
}

@test "run_job re-arms the failure alert after a success" {
  stub_job_script backup/appdata_backup.sh 'true'
  mkdir -p "$PILAB_STATE_DIR"
  echo "hash 1" >"$PILAB_STATE_DIR/alert-job-appdata-backup.state"
  bash "$REPO_DIR/scripts/run_job.sh" appdata-backup
  [ ! -f "$PILAB_STATE_DIR/alert-job-appdata-backup.state" ]
}

@test "notify_job_failure alerts once per failing job" {
  bash "$REPO_DIR/scripts/ops/notify_job_failure.sh" appdata-backup
  bash "$REPO_DIR/scripts/ops/notify_job_failure.sh" appdata-backup
  [ "$(alerts_sent)" -eq 1 ]
  grep -q "pi-lab job failed: appdata-backup" "$STUB_LOG"
}

@test "install renders templates, copies timers and enables only the selected groups" {
  export PI_LAB_JOB_GROUPS="core"
  run bash "$REPO_DIR/scripts/install_automation.sh"
  [ "$status" -eq 0 ]
  refute grep -rq "__REPO_DIR__" "$SYSTEMD_USER_DIR"
  grep -q "ExecStart=/bin/bash $REPO_DIR/scripts/run_job.sh %i" "$SYSTEMD_USER_DIR/pi-lab-job@.service"
  [ -f "$SYSTEMD_USER_DIR/appdata-backup.timer" ]
  grep -q "systemctl --user enable --now .*appdata-backup.timer" "$STUB_LOG"
  refute_line_with "$STUB_LOG" "enable --now" "mastodon-health.timer"
  grep "disable --now" "$STUB_LOG" | grep -q "mastodon-health.timer"
}

@test "install removes the pre-template per-job units" {
  mkdir -p "$SYSTEMD_USER_DIR"
  echo legacy >"$SYSTEMD_USER_DIR/appdata-backup.service"
  PI_LAB_JOB_GROUPS=core run bash "$REPO_DIR/scripts/install_automation.sh"
  [ "$status" -eq 0 ]
  [ ! -f "$SYSTEMD_USER_DIR/appdata-backup.service" ]
}

@test "install auto-detects the mastodon group from a real domain" {
  echo "MASTODON_LOCAL_DOMAIN=social.lscaturchio.xyz" >"$ENV_FILE"
  run bash "$REPO_DIR/scripts/install_automation.sh"
  [ "$status" -eq 0 ]
  grep "enable --now" "$STUB_LOG" | grep -q "mastodon-health.timer"
}

@test "install leaves mastodon off for the example domain" {
  echo "MASTODON_LOCAL_DOMAIN=social.example.com" >"$ENV_FILE"
  run bash "$REPO_DIR/scripts/install_automation.sh"
  refute_line_with "$STUB_LOG" "enable --now" "mastodon-health.timer"
}

@test "install refuses a timer without a job row" {
  cp "$REPO_DIR/scripts/systemd/appdata-backup.timer" "$REPO_DIR/scripts/systemd/orphan.timer"
  run bash "$REPO_DIR/scripts/install_automation.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *"timer orphan.timer has no row"* ]]
}

@test "install retires jobs that no longer exist" {
  mkdir -p "$SYSTEMD_USER_DIR"
  echo old >"$SYSTEMD_USER_DIR/mastodon-weekly-report.timer"
  echo old >"$SYSTEMD_USER_DIR/mastodon-weekly-report.service"
  PI_LAB_JOB_GROUPS=core run bash "$REPO_DIR/scripts/install_automation.sh"
  [ "$status" -eq 0 ]
  [ ! -f "$SYSTEMD_USER_DIR/mastodon-weekly-report.timer" ]
  grep -q "disable --now mastodon-weekly-report.timer" "$STUB_LOG"
}

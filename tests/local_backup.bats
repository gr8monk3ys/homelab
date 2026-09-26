#!/usr/bin/env bats
# Local backup module (scripts/lib/local_backup.sh), through its interface.

load helpers

setup() {
  pilab_test_setup
  export APPDATA_BACKUP_DIR="$BATS_TEST_TMPDIR/appdata"
}

in_script() { # run a snippet as its own script, the way a backup job does
  bash -c "source '$REPO_ROOT/scripts/lib/local_backup.sh'; set -euo pipefail; $1"
}

@test "a committed backup has a manifest, verifiable checksums and becomes LATEST" {
  run in_script 'local_backup_begin appdata; echo data >"$LOCAL_BACKUP_DIR/a.dump"; local_backup_commit note=x'
  [ "$status" -eq 0 ]
  latest="$(in_script 'local_backup_latest appdata')"
  [ -n "$latest" ]
  (cd "$latest" && sha256sum --quiet -c SHA256SUMS)
  grep -qx "note=x" "$latest/manifest.txt"
  grep -qx "set=appdata" "$latest/manifest.txt"
  [ "$(in_script 'local_backup_age_hours appdata')" -eq 0 ]
}

@test "an interrupted backup leaves nothing behind and LATEST untouched" {
  in_script 'local_backup_begin appdata; echo 1 >"$LOCAL_BACKUP_DIR/a"; local_backup_commit'
  before="$(in_script 'local_backup_latest appdata')"
  sleep 1
  run in_script 'local_backup_begin appdata; echo partial >"$LOCAL_BACKUP_DIR/a"; exit 3'
  [ "$status" -eq 3 ]
  [ "$(in_script 'local_backup_latest appdata')" = "$before" ]
  [ "$(find "$APPDATA_BACKUP_DIR" -mindepth 1 -maxdepth 1 -type d | wc -l)" -eq 1 ]
}

@test "no backup yet reads as empty latest and age -1" {
  [ -z "$(in_script 'local_backup_latest appdata')" ]
  [ "$(in_script 'local_backup_age_hours appdata')" -eq -1 ]
}

@test "rotation removes backups past retention but never the new one" {
  mkdir -p "$APPDATA_BACKUP_DIR/2020-01-01T00-00-00Z"
  touch -d '2020-01-01' "$APPDATA_BACKUP_DIR/2020-01-01T00-00-00Z"
  APPDATA_BACKUP_KEEP_DAYS=0 in_script 'local_backup_begin appdata; echo 1 >"$LOCAL_BACKUP_DIR/a"; local_backup_commit'
  [ ! -e "$APPDATA_BACKUP_DIR/2020-01-01T00-00-00Z" ]
  [ -n "$(in_script 'local_backup_latest appdata')" ]
}

@test "unknown sets are rejected" {
  run in_script 'local_backup_begin photos'
  [ "$status" -ne 0 ]
  [[ "$output" == *"unknown backup set or field: photos"* ]]
}

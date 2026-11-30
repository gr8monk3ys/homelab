#!/usr/bin/env bats
# Ops library (scripts/lib/common.sh), tested through its interface.

load helpers

setup() {
  pilab_test_setup
  # shellcheck source=scripts/lib/common.sh
  source "$REPO_ROOT/scripts/lib/common.sh"
}

@test "pilab_init loads .env and exports its values" {
  printf 'PI_LAB_ALERT_URL=http://ntfy.test/topic\nFOO_BAR=baz\n' >"$ENV_FILE"
  pilab_init test
  [ "$FOO_BAR" = baz ]
  run bash -c 'echo "$FOO_BAR"'
  [ "$output" = baz ]
  [ -d "$PILAB_STATE_DIR" ]
}

@test "profiles: all on when COMPOSE_PROFILES is absent, only the listed ones otherwise" {
  pilab_init test
  profile_enabled media
  profile_enabled docs

  echo "COMPOSE_PROFILES=docs" >"$ENV_FILE"
  pilab_init test
  profile_enabled docs
  refute profile_enabled media

  # A value already in the environment wins over .env, so start from unset.
  unset COMPOSE_PROFILES
  echo "COMPOSE_PROFILES=" >"$ENV_FILE"
  pilab_init test
  refute profile_enabled docs
  refute profile_enabled media
}

@test "stop_disabled_profiles stops only running services of a profile that is off" {
  echo "COMPOSE_PROFILES=docs" >"$ENV_FILE"
  pilab_init test
  export STUB_DOCKER_PS=$'pihole\njellyfin\nnextcloud'
  run stop_disabled_profiles
  [ "$status" -eq 0 ]
  [[ "$output" == *"profile 'media' is off: stopping jellyfin"* ]]
  grep -q " stop jellyfin$" "$STUB_LOG"
  refute grep -qE " stop .*(nextcloud|pihole)" "$STUB_LOG"
}

@test "stop_disabled_profiles does nothing when every profile is on" {
  pilab_init test
  export STUB_DOCKER_PS=$'pihole\njellyfin\nnextcloud'
  run stop_disabled_profiles
  [ "$status" -eq 0 ]
  refute grep -q " stop " "$STUB_LOG"
}

@test "pilab_init tolerates a missing .env" {
  pilab_init test
  [ "$PILAB_TAG" = test ]
}

@test "notify posts title, priority, tags and body to PI_LAB_ALERT_URL" {
  PI_LAB_ALERT_URL=http://ntfy.test/topic
  notify "Disk full" high "warning,floppy_disk" "sda at 97%"
  run cat "$STUB_LOG"
  [[ "$output" == *"Title: Disk full"* ]]
  [[ "$output" == *"Priority: high"* ]]
  [[ "$output" == *"Tags: warning,floppy_disk"* ]]
  [[ "$output" == *"sda at 97%"* ]]
  [[ "$output" == *"http://ntfy.test/topic"* ]]
}

@test "notify prefers a caller-set ALERT_URL over the global URL" {
  PI_LAB_ALERT_URL=http://ntfy.test/global
  ALERT_URL=http://ntfy.test/mastodon
  notify t default "" body
  run cat "$STUB_LOG"
  [[ "$output" == *"http://ntfy.test/mastodon"* ]]
  [[ "$output" != *"global"* ]]
}

@test "notify falls back to the local ntfy topic" {
  notify t default "" body
  run cat "$STUB_LOG"
  [[ "$output" == *"http://127.0.0.1:2586/pi-lab-alerts"* ]]
}

@test "notify omits the Tags header when no tags are given" {
  notify t default "" body
  run cat "$STUB_LOG"
  [[ "$output" != *"Tags:"* ]]
}

@test "notify returns non-zero when delivery fails" {
  export STUB_CURL_FAIL=1
  run notify t default "" body
  [ "$status" -ne 0 ]
  [[ "$output" == *"alert not delivered"* ]]
}

@test "alert_once sends the first time and suppresses an identical repeat" {
  alert_once disk "Disk" high warning "sda at 97%"
  [ "$ALERT_SENT" = true ]
  alert_once disk "Disk" high warning "sda at 97%"
  [ "$ALERT_SENT" = false ]
  [ "$(alerts_sent)" -eq 1 ]
}

@test "alert_once sends again when the body changes" {
  alert_once disk "Disk" high warning "sda at 97%"
  alert_once disk "Disk" high warning "sda at 99%"
  [ "$ALERT_SENT" = true ]
  [ "$(alerts_sent)" -eq 2 ]
}

@test "alert_once repeats an unchanged alert after the repeat window" {
  ALERT_REPEAT_SECONDS=0
  alert_once disk "Disk" high warning "same"
  alert_once disk "Disk" high warning "same"
  [ "$(alerts_sent)" -eq 2 ]
}

@test "alert_once keys are independent" {
  alert_once a "A" high "" "same"
  alert_once b "B" high "" "same"
  [ "$(alerts_sent)" -eq 2 ]
}

@test "alert_once retries next run when delivery failed" {
  STUB_CURL_FAIL=1 alert_once disk "Disk" high "" "same"
  [ "$ALERT_SENT" = false ]
  alert_once disk "Disk" high "" "same"
  [ "$ALERT_SENT" = true ]
}

@test "alert_clear re-arms a suppressed alert" {
  alert_once disk "Disk" high "" "same"
  alert_clear disk
  alert_once disk "Disk" high "" "same"
  [ "$(alerts_sent)" -eq 2 ]
}

@test "alert_once survives a corrupt state file" {
  mkdir -p "$PILAB_STATE_DIR"
  echo "garbage not-a-number" >"$PILAB_STATE_DIR/alert-disk.state"
  alert_once disk "Disk" high "" "same"
  [ "$ALERT_SENT" = true ]
}

@test "with_lock runs the command and propagates its status" {
  run with_lock t bash -c 'echo inside; exit 3'
  [ "$status" -eq 3 ]
  [ "$output" = inside ]
}

@test "with_lock serialises holders of the same lock" {
  PILAB_LOCK_TIMEOUT=0
  with_lock busy sleep 2 &
  sleep 0.5
  run with_lock busy true
  wait
  [ "$status" -ne 0 ]
  [[ "$output" == *"timed out waiting for lock: busy"* ]]
}

@test "age_hours understands epochs, ISO and file-name timestamps" {
  [ "$(age_hours "$(( $(date +%s) - 7200 ))")" -eq 2 ]
  [ "$(age_hours "$(date -u -d '-3 hours' +%Y-%m-%dT%H:%M:%SZ)")" -eq 3 ]
  [ "$(age_hours "$(date -u -d '-5 hours' +%Y-%m-%dT%H-%M-%SZ)")" -eq 5 ]
  [ "$(age_hours "")" -eq -1 ]
  [ "$(age_hours "not a date")" -eq -1 ]
}

@test "kv_get returns the last value and keeps '=' inside values" {
  text=$'A=1\nURL=https://x.test/?a=b\nA=2'
  [ "$(kv_get A "$text")" = 2 ]
  [ "$(kv_get URL "$text")" = "https://x.test/?a=b" ]
  [ -z "$(kv_get MISSING "$text")" ]
}

@test "is_placeholder recognises unset and change-me values" {
  is_placeholder ""
  is_placeholder change-me
  is_placeholder change-me-generate-with-openssl
  refute is_placeholder "s3cr3t"
}

@test "require_cmds dies naming the missing command" {
  run require_cmds bash definitely-not-a-command
  [ "$status" -eq 1 ]
  [[ "$output" == *"required command missing: definitely-not-a-command"* ]]
}

@test "env_get returns the last assignment and keeps '=' in values" {
  printf 'A=1\nURL=https://x.test/?a=b\nA=2\n' >"$ENV_FILE"
  [ "$(env_get A)" = 2 ]
  [ "$(env_get URL)" = "https://x.test/?a=b" ]
  [ -z "$(env_get MISSING)" ]
}

@test "env_set replaces in place, appends when absent and keeps the file private" {
  printf '# comment\nA=1\nB=2\n' >"$ENV_FILE"
  env_set A 'new\value&with|chars'
  env_set C 3
  [ "$(env_get A)" = 'new\value&with|chars' ]
  [ "$(env_get C)" = 3 ]
  [ "$(head -n 1 "$ENV_FILE")" = "# comment" ]
  [ "$(grep -c '^A=' "$ENV_FILE")" -eq 1 ]
  [ "$(stat -c %a "$ENV_FILE")" = 600 ]
}

@test "pg_dump_readable validates inside the database's own container" {
  echo dump >"$BATS_TEST_TMPDIR/x.dump"
  pg_dump_readable nextcloud-db "$BATS_TEST_TMPDIR/x.dump"
  grep -q "docker exec -i nextcloud-db sh -c" "$STUB_LOG"
  STUB_DOCKER_RUN_STATUS=1 run pg_dump_readable nextcloud-db "$BATS_TEST_TMPDIR/x.dump"
  [ "$status" -ne 0 ]
}

@test "branch_checkout starts an orphan branch for writers and refuses readers" {
  remote="$BATS_TEST_TMPDIR/remote.git"
  git init -q --bare "$remote"
  run branch_checkout "$BATS_TEST_TMPDIR/r" "$remote" data read
  [ "$status" -ne 0 ]
  branch_checkout "$BATS_TEST_TMPDIR/w" "$remote" data write
  echo one >"$BATS_TEST_TMPDIR/w/f"
  git -C "$BATS_TEST_TMPDIR/w" add f
  git -C "$BATS_TEST_TMPDIR/w" commit -qm one
  git -C "$BATS_TEST_TMPDIR/w" push -q origin data
  echo stray >"$BATS_TEST_TMPDIR/w/untracked"
  branch_checkout "$BATS_TEST_TMPDIR/w" "$remote" data write
  [ ! -e "$BATS_TEST_TMPDIR/w/untracked" ]
  branch_checkout "$BATS_TEST_TMPDIR/r" "$remote" data read
  [ "$(cat "$BATS_TEST_TMPDIR/r/f")" = one ]
}

@test "the .env parser follows compose's dotenv rules and never executes anything" {
  cat >"$ENV_FILE" <<'ENV'
# comment
PLAIN=abc
SPACED=two words
INLINE=value # trailing comment
HASHED=pass#word
SINGLE='lit$HOME;`id`'
DOUBLE="x ${PLAIN} y"
BARE_REF=$PLAIN/z
DOLLAR=ab$1cd
export EXPORTED=1
EMPTY=
ENV
  pilab_init test
  [ "$PLAIN" = abc ]
  [ "$SPACED" = "two words" ]
  [ "$INLINE" = value ]
  [ "$HASHED" = "pass#word" ]
  [ "$SINGLE" = 'lit$HOME;`id`' ]
  [ "$DOUBLE" = "x abc y" ]
  [ "$BARE_REF" = abc/z ]
  [ "$DOLLAR" = 'ab$1cd' ]
  [ "$EXPORTED" = 1 ]
  [ -z "$EMPTY" ]
}

@test "the environment wins over .env, and later .env lines win over earlier ones" {
  printf 'FROM_ENV=file\nTWICE=first\nTWICE=second\n' >"$ENV_FILE"
  export FROM_ENV=environment
  pilab_init test
  [ "$FROM_ENV" = environment ]
  [ "$TWICE" = second ]
}

@test "env_set quotes values that need it and exports the new value" {
  printf 'A=old\n' >"$ENV_FILE"
  pilab_init test
  env_set A 'p@ss word$x'
  [ "$A" = 'p@ss word$x' ]
  [ "$(env_get A)" = 'p@ss word$x' ]
  grep -qx "A='p@ss word\$x'" "$ENV_FILE"
}

@test "mastodon_enabled is false for placeholders and example domains" {
  for d in "" change-me social.example.com example.com; do
    MASTODON_LOCAL_DOMAIN="$d" run mastodon_enabled
    [ "$status" -ne 0 ]
  done
  MASTODON_LOCAL_DOMAIN=social.myexample.com mastodon_enabled
  MASTODON_LOCAL_DOMAIN=social.lscaturchio.xyz mastodon_enabled
}

@test "pg_dump_readable falls back to the compose image when the database is down" {
  echo dump >"$BATS_TEST_TMPDIR/x.dump"
  export STUB_DOCKER_RUNNING=false
  export STUB_DOCKER_CONFIG_JSON='{"services":{"mastodon-db":{"image":"postgres:14.24-alpine"}}}'
  pg_dump_readable mastodon-db "$BATS_TEST_TMPDIR/x.dump"
  grep -q "docker run --rm -i postgres:14.24-alpine sh -c" "$STUB_LOG"
  refute grep -q "docker exec -i mastodon-db" "$STUB_LOG"
}

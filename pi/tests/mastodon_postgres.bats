#!/usr/bin/env bats
# scripts/apps/mastodon_postgres_upgrade.sh guards. The dump/restore itself was
# exercised end to end against real postgres:14 and :17 containers, including
# the automatic rollback; these cover the refusals that must never touch data.

load helpers

setup() {
  pilab_test_setup
  mkdir -p "$REPO_DIR/scripts" "$REPO_DIR/mastodon/postgres"
  cp -r "$REPO_ROOT/scripts/." "$REPO_DIR/scripts/"
  echo "MASTODON_LOCAL_DOMAIN=social.pilab-test.org" >"$ENV_FILE"
}

upgrade() { bash "$REPO_DIR/scripts/apps/mastodon_postgres_upgrade.sh" "$@"; }
db_image() { export STUB_DOCKER_CONFIG_JSON="{\"services\":{\"mastodon-db\":{\"image\":\"postgres:$1\"}}}"; }

@test "refuses when Mastodon is not configured" {
  echo "MASTODON_LOCAL_DOMAIN=example.com" >"$ENV_FILE"
  run upgrade
  [ "$status" -ne 0 ]
  [[ "$output" == *"Mastodon is not configured"* ]]
}

@test "does nothing when already on the target major" {
  db_image 17.4-alpine
  run upgrade --to 17.11-alpine
  [ "$status" -eq 0 ]
  [[ "$output" == *"already on Postgres 17"* ]]
  refute grep -q " stop " "$STUB_LOG"
}

@test "a failed safety backup stops it before anything changes" {
  db_image 14.24-alpine
  printf '#!/usr/bin/env bash\nexit 1\n' >"$REPO_DIR/scripts/backup/mastodon_backup.sh"
  run upgrade
  [ "$status" -ne 0 ]
  [[ "$output" == *"backup failed; nothing was changed"* ]]
  refute grep -q " stop " "$STUB_LOG"
  [ -d "$REPO_DIR/mastodon/postgres" ]
  refute grep -q MASTODON_POSTGRES_TAG "$ENV_FILE"
}

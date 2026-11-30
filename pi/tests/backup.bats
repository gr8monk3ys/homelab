#!/usr/bin/env bats
# Backup pipeline end to end: local backup -> offsite copy -> restore drill, per
# Backup set, against a local bare git remote and a stubbed docker.

load helpers

setup() {
  pilab_test_setup
  mkdir -p "$REPO_DIR/scripts"
  cp -r "$REPO_ROOT/scripts/." "$REPO_DIR/scripts/"
  cp "$REPO_ROOT/docker-compose.yml" "$REPO_ROOT/docker-compose.mastodon.yml" "$REPO_DIR/"
  export PI_LAB_BACKUP_PASSPHRASE="correct horse battery staple"
  export PI_LAB_BACKUP_REMOTE="$BATS_TEST_TMPDIR/remote.git"
  export PI_LAB_BACKUP_REPO_DIR="$BATS_TEST_TMPDIR/clone"
  git init -q --bare "$PI_LAB_BACKUP_REMOTE"
  cat >"$ENV_FILE" <<ENV
PIHOLE_WEBPASSWORD=s3cret
MASTODON_LOCAL_DOMAIN=social.test
ENV
}

script() { bash "$REPO_DIR/scripts/$1" "${@:2}"; }

@test "secrets: backup then restore drill round-trips .env and extra secret files" {
  mkdir -p "$REPO_DIR/n8n" "$REPO_DIR/wireguard/server" "$HOME/.zeroclaw"
  echo '{"encryptionKey":"x"}' >"$REPO_DIR/n8n/config"
  echo "privkey" >"$REPO_DIR/wireguard/server/privatekey-server"
  echo "cfg" >"$HOME/.zeroclaw/config.toml"

  run script backup/secrets_backup.sh
  [ "$status" -eq 0 ]
  [[ "$output" == *"source=.env+wireguard/server+n8n/config+.zeroclaw"* ]]

  keep="$BATS_TEST_TMPDIR/restore"
  run script backup/restore_drill.sh secrets --extract-to "$keep"
  [ "$status" -eq 0 ]
  [[ "$output" == *"restore_drill=ok"* ]]
  [[ "$output" == *"env_keys=2"* ]]
  [ "$(cat "$keep/wireguard/server/privatekey-server")" = privkey ]
  [ "$(cat "$keep/.zeroclaw/config.toml")" = cfg ]
}

@test "secrets: the drill fails when this host uses zeroclaw but the copy lacks it" {
  script backup/secrets_backup.sh
  mkdir -p "$HOME/.zeroclaw"
  run script backup/restore_drill.sh secrets
  [ "$status" -ne 0 ]
  [[ "$output" == *"missing .zeroclaw/"* ]]
}

@test "appdata: local backup, offsite push and drill" {
  mkdir -p "$REPO_DIR/vaultwarden/attachments"
  python3 -c 'import sqlite3,sys; c=sqlite3.connect(sys.argv[1]); c.execute("create table t(x)"); c.commit()' \
    "$REPO_DIR/vaultwarden/db.sqlite3"
  echo "att" >"$REPO_DIR/vaultwarden/attachments/a"

  run script backup/appdata_backup.sh
  [ "$status" -eq 0 ]
  latest="$HOME/.local/state/appdata-backups/LATEST"
  [ -L "$latest" ]
  (cd "$latest/" && sha256sum --quiet -c SHA256SUMS)
  grep -q "vaultwarden-db.sqlite3" "$latest/SHA256SUMS"

  run script backup/offsite_push.sh appdata
  [ "$status" -eq 0 ]
  run script backup/restore_drill.sh appdata
  [ "$status" -eq 0 ]
  [[ "$output" == *"vaultwarden-db.sqlite3=ok"* ]]
}

@test "appdata: backup without Vaultwarden still produces valid checksums" {
  run script backup/appdata_backup.sh
  [ "$status" -eq 0 ]
  (cd "$HOME/.local/state/appdata-backups/LATEST/" && sha256sum --quiet -c SHA256SUMS)
}

@test "appdata: with the docs profile off, backup and drill skip the database dumps" {
  echo "COMPOSE_PROFILES=media" >>"$ENV_FILE"
  run script backup/appdata_backup.sh
  [ "$status" -eq 0 ]
  latest="$HOME/.local/state/appdata-backups/LATEST"
  [ ! -e "$latest/nextcloud.dump" ]
  refute grep -q "pg_dump" "$STUB_LOG"
  grep -q "docs profile off" "$latest/manifest.txt"

  script backup/offsite_push.sh appdata
  run script backup/restore_drill.sh appdata
  [ "$status" -eq 0 ]
  [[ "$output" == *"db_dumps=not checked (docs profile off)"* ]]
}

@test "appdata: an unreadable dump fails the backup and leaves LATEST alone" {
  export STUB_DOCKER_RUN_STATUS=1
  run script backup/appdata_backup.sh
  [ "$status" -ne 0 ]
  [[ "$output" == *"pg_restore cannot read nextcloud.dump"* ]]
  [ ! -e "$HOME/.local/state/appdata-backups/LATEST" ]
  [ -z "$(ls "$HOME/.local/state/appdata-backups")" ]
}

@test "mastodon: local backup, offsite push and drill" {
  run script backup/mastodon_backup.sh
  [ "$status" -eq 0 ]
  run script backup/offsite_push.sh mastodon
  [ "$status" -eq 0 ]
  run script backup/restore_drill.sh mastodon
  [ "$status" -eq 0 ]
  [[ "$output" == *"media_archive_bytes="* ]]
}

@test "offsite_push refuses when no local backup has completed" {
  run script backup/offsite_push.sh appdata
  [ "$status" -ne 0 ]
  [[ "$output" == *"no complete local appdata backup"* ]]
}

@test "restore drill notifies on success only when asked" {
  script backup/secrets_backup.sh
  script backup/restore_drill.sh secrets
  [ "$(alerts_sent)" -eq 0 ]
  PI_LAB_RESTORE_DRILL_NOTIFY_SUCCESS=true script backup/restore_drill.sh secrets
  [ "$(alerts_sent)" -eq 1 ]
}

@test "bootstrap_backup_passphrase replaces the placeholder but never a real value" {
  echo "PI_LAB_BACKUP_PASSPHRASE=change-me" >>"$ENV_FILE"
  run script backup/bootstrap_backup_passphrase.sh
  [ "$status" -eq 0 ]
  value="$(grep '^PI_LAB_BACKUP_PASSPHRASE=' "$ENV_FILE" | cut -d= -f2-)"
  [ "${#value}" -ge 40 ]
  [ "$(grep -c '^PI_LAB_BACKUP_PASSPHRASE=' "$ENV_FILE")" -eq 1 ]

  run script backup/bootstrap_backup_passphrase.sh
  [[ "$output" == *"already set"* ]]
  [ "$(grep '^PI_LAB_BACKUP_PASSPHRASE=' "$ENV_FILE" | cut -d= -f2-)" = "$value" ]
}

@test "appdata: hand-built app config in sqlite is captured and integrity-checked" {
  mkdir -p "$REPO_DIR/npm/data" "$REPO_DIR/grafana"
  for db in npm/data/database.sqlite grafana/grafana.db; do
    python3 -c 'import sqlite3,sys; c=sqlite3.connect(sys.argv[1]); c.execute("create table t(x)"); c.commit()' "$REPO_DIR/$db"
  done
  run script backup/appdata_backup.sh
  [ "$status" -eq 0 ]
  script backup/offsite_push.sh appdata
  run script backup/restore_drill.sh appdata
  [ "$status" -eq 0 ]
  [[ "$output" == *"npm-database.sqlite=ok"* ]]
  [[ "$output" == *"grafana.db=ok"* ]]
  [[ "$output" == *"skipped="*"uptime-kuma/kuma.db (absent)"* ]]
}

@test "appdata: unreadable app files raise one backup-gap alert instead of a silent skip" {
  mkdir -p "$REPO_DIR/grafana"
  python3 -c 'import sqlite3,sys; c=sqlite3.connect(sys.argv[1]); c.execute("create table t(x)"); c.commit()' "$REPO_DIR/grafana/grafana.db"
  # Stand in for a file the backup user can't read (root ignores mode bits).
  chmod 000 "$REPO_DIR/grafana/grafana.db"
  if [ -r "$REPO_DIR/grafana/grafana.db" ]; then skip "running as root: mode bits don't apply"; fi
  run script backup/appdata_backup.sh
  [ "$status" -eq 0 ]
  grep -q "pi-lab backup gap" "$STUB_LOG"
}

@test "appdata: a stopped WAL database in a read-only directory is still copied" {
  mkdir -p "$REPO_DIR/uptime-kuma"
  python3 -c 'import sqlite3,sys; c=sqlite3.connect(sys.argv[1]); c.execute("pragma journal_mode=wal"); c.execute("create table t(x)"); c.commit(); c.close()' "$REPO_DIR/uptime-kuma/kuma.db"
  rm -f "$REPO_DIR"/uptime-kuma/kuma.db-*
  chmod 555 "$REPO_DIR/uptime-kuma"
  run script backup/appdata_backup.sh
  chmod 755 "$REPO_DIR/uptime-kuma"
  [ "$status" -eq 0 ]
  [ -s "$HOME/.local/state/appdata-backups/LATEST/uptime-kuma.db" ]
}

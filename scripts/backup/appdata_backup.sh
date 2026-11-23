#!/usr/bin/env bash
# Local app-data backup for state not covered by the Mastodon or secrets sets,
# as a Local backup of the "appdata" set:
#   - Nextcloud and Paperless Postgres (pg_dump custom format, validated), when
#     the docs profile is on
#   - Vaultwarden: online sqlite copy + data dir (attachments, sends, keys)
#   - small hand-built config that lives in sqlite: NPM proxy hosts,
#     Grafana dashboards, Uptime Kuma monitors
# offsite_push.sh ships it offsite.
#
# Not included, deliberately: Nextcloud user files (nextcloud/data) and Paperless
# documents (paperless/media) — too large for the git-branch offsite adapter.
set -euo pipefail

# shellcheck source=scripts/lib/local_backup.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/local_backup.sh"
pilab_init appdata-backup
require_cmds docker tar sha256sum find python3

local_backup_begin appdata
out="$LOCAL_BACKUP_DIR"

dump_db() { # <container> <db/user> <file>
  log "dumping $2 from $1"
  docker exec "$1" pg_dump -U "$2" -d "$2" -Fc >"$out/$3" || die "$2 pg_dump failed"
  [[ -s "$out/$3" ]] || die "$2 dump is empty"
  pg_dump_readable "$1" "$out/$3" || die "pg_restore cannot read $3"
}

skipped=()
unreadable=()
if profile_enabled docs; then
  dump_db nextcloud-db nextcloud nextcloud.dump
  dump_db paperless-db paperless paperless.dump
else
  skipped+=("nextcloud.dump paperless.dump (docs profile off)")
fi

# Online (consistent while the app runs) copy of a live sqlite database.
sqlite_copy() { # <repo-relative db> <file name in the backup>
  local db="$REPO_DIR/$1"
  if [[ ! -e "$db" ]]; then
    skipped+=("$1 (absent)")
  elif [[ ! -r "$db" ]]; then
    unreadable+=("$1")
    skipped+=("$1 (unreadable by $(id -un))")
    warn "$1 is not readable by $(id -un); it is missing from this backup"
  else
    log "copying $1 (sqlite online backup)"
    python3 - "$db" "$out/$2" <<'PY' || die "sqlite backup of $1 failed"
import sqlite3, sys

def copy(uri):
    src, dst = sqlite3.connect(uri, uri=True), sqlite3.connect(sys.argv[2])
    with dst:
        src.backup(dst)
    dst.close(); src.close()

try:
    copy(f"file:{sys.argv[1]}?mode=ro")
except sqlite3.OperationalError:
    # A cleanly stopped WAL database whose directory we can't write: read-only
    # needs to create -shm. Nothing is writing it, so read it as immutable.
    copy(f"file:{sys.argv[1]}?immutable=1")
PY
  fi
}

sqlite_copy vaultwarden/db.sqlite3 vaultwarden-db.sqlite3
if [[ -d "$REPO_DIR/vaultwarden" ]]; then
  tar -C "$REPO_DIR/vaultwarden" --exclude='./db.sqlite3*' --exclude='./icon_cache' --exclude='./tmp' \
    -czf "$out/vaultwarden-data.tar.gz" . || die "vaultwarden data archive failed"
fi
sqlite_copy npm/data/database.sqlite npm-database.sqlite
sqlite_copy grafana/grafana.db grafana.db
sqlite_copy uptime-kuma/kuma.db uptime-kuma.db

local_backup_commit "not_included=nextcloud/data paperless/media" "skipped=${skipped[*]}"

# Files that exist but can't be read are a silent gap unless someone hears about it.
if ((${#unreadable[@]} > 0)); then
  alert_once appdata-unreadable "pi-lab backup gap" default "warning,floppy_disk" \
    "The appdata backup could not read: ${unreadable[*]}. Grant read access with: make harden"
else
  alert_clear appdata-unreadable
fi

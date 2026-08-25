#!/usr/bin/env bash
# App-data backup for services whose state is NOT covered by the Mastodon or
# secrets backups: Nextcloud DB, Paperless DB, Vaultwarden.
# - Stops nothing; uses docker exec pg_dump for the Postgres databases and an
#   online sqlite backup for Vaultwarden.
# - Nextcloud user files (nextcloud/data) and Paperless documents
#   (paperless/media) are large; this script backs up the databases plus the
#   full Vaultwarden data dir. Extend deliberately if you want file data too.
set -euo pipefail
umask 077

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="${REPO_DIR:-$(cd "$SCRIPT_DIR/../.." && pwd)}"
ENV_FILE="${ENV_FILE:-$REPO_DIR/.env}"

if [[ -f "$ENV_FILE" ]]; then
  set -a
  # shellcheck disable=SC1090
  source "$ENV_FILE"
  set +a
fi

BACKUP_ROOT="${APPDATA_BACKUP_DIR:-$HOME/.local/state/appdata-backups}"
BACKUP_KEEP_DAYS="${APPDATA_BACKUP_KEEP_DAYS:-14}"
ALERT_URL="${PI_LAB_ALERT_URL:-}"
TIMESTAMP="$(date -u +%Y-%m-%dT%H-%M-%SZ)"
SNAPSHOT_DIR="$BACKUP_ROOT/$TIMESTAMP"

log() { echo "[appdata-backup] $*"; }

alert() {
  if [[ -n "$ALERT_URL" ]] && command -v curl >/dev/null 2>&1; then
    curl -fsS -m 10 -H "Title: appdata backup FAILED" -d "$*" "$ALERT_URL" >/dev/null 2>&1 || true
  fi
}

die() {
  echo "[appdata-backup] ERROR: $*" >&2
  alert "$*"
  exit 1
}

for cmd in docker tar sha256sum find; do
  command -v "$cmd" >/dev/null 2>&1 || die "required command missing: $cmd"
done

mkdir -p "$SNAPSHOT_DIR"
log "Starting backup at $TIMESTAMP"

# ── Nextcloud PostgreSQL ──────────────────────────────────────────────────────
log "Dumping Nextcloud PostgreSQL (custom format)"
docker exec nextcloud-db pg_dump -U nextcloud -d nextcloud -Fc \
  > "$SNAPSHOT_DIR/nextcloud.dump" \
  || die "nextcloud pg_dump failed"
[[ -s "$SNAPSHOT_DIR/nextcloud.dump" ]] || die "nextcloud dump is empty"

# ── Paperless PostgreSQL ──────────────────────────────────────────────────────
log "Dumping Paperless PostgreSQL (custom format)"
docker exec paperless-db pg_dump -U paperless -d paperless -Fc \
  > "$SNAPSHOT_DIR/paperless.dump" \
  || die "paperless pg_dump failed"
[[ -s "$SNAPSHOT_DIR/paperless.dump" ]] || die "paperless dump is empty"

# ── Vaultwarden (sqlite + attachments/keys) ───────────────────────────────────
VW_DIR="$REPO_DIR/vaultwarden"
VW_DB="$VW_DIR/db.sqlite3"
if [[ -f "$VW_DB" ]]; then
  log "Snapshotting Vaultwarden sqlite database (online backup)"
  if command -v sqlite3 >/dev/null 2>&1; then
    sqlite3 "$VW_DB" ".backup '$SNAPSHOT_DIR/vaultwarden-db.sqlite3'" \
      || die "vaultwarden sqlite3 .backup failed"
  elif command -v python3 >/dev/null 2>&1; then
    python3 - "$VW_DB" "$SNAPSHOT_DIR/vaultwarden-db.sqlite3" <<'PY' || die "vaultwarden python sqlite backup failed"
import sqlite3, sys
src = sqlite3.connect(sys.argv[1])
dst = sqlite3.connect(sys.argv[2])
with dst:
    src.backup(dst)
dst.close(); src.close()
PY
  else
    die "neither sqlite3 nor python3 available for a consistent Vaultwarden backup"
  fi
  [[ -s "$SNAPSHOT_DIR/vaultwarden-db.sqlite3" ]] || die "vaultwarden db snapshot is empty"

  log "Archiving Vaultwarden data dir (attachments, sends, rsa keys, config)"
  tar -C "$VW_DIR" \
    --exclude='./db.sqlite3' --exclude='./db.sqlite3-wal' --exclude='./db.sqlite3-shm' \
    --exclude='./icon_cache' --exclude='./tmp' \
    -czf "$SNAPSHOT_DIR/vaultwarden-data.tar.gz" . \
    || die "vaultwarden data archive failed"
else
  log "WARNING: $VW_DB not found — skipping Vaultwarden"
fi

# ── Manifest, checksums, retention ────────────────────────────────────────────
cat > "$SNAPSHOT_DIR/manifest.txt" <<MANIFEST
timestamp_utc=$TIMESTAMP
hostname=$(hostname)
backup_root=$BACKUP_ROOT
contents=nextcloud.dump paperless.dump vaultwarden-db.sqlite3 vaultwarden-data.tar.gz
note=Nextcloud user files (nextcloud/data) and Paperless media (paperless/media) are NOT included.
MANIFEST

(
  cd "$SNAPSHOT_DIR"
  sha256sum ./* > SHA256SUMS
)

ln -sfn "$TIMESTAMP" "$BACKUP_ROOT/LATEST"

if [[ "$BACKUP_KEEP_DAYS" =~ ^[0-9]+$ ]]; then
  find "$BACKUP_ROOT" -mindepth 1 -maxdepth 1 -type d -name '20*' -mtime "+$BACKUP_KEEP_DAYS" -print -exec rm -rf {} +
fi

log "Backup complete: $SNAPSHOT_DIR"
ls -lh "$SNAPSHOT_DIR"

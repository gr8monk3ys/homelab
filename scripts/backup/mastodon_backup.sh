#!/usr/bin/env bash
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

BACKUP_ROOT="${MASTODON_BACKUP_DIR:-$HOME/.local/state/mastodon-backups}"
BACKUP_KEEP_DAYS="${MASTODON_BACKUP_KEEP_DAYS:-14}"
COMPOSE_ARGS=(-f "$REPO_DIR/docker-compose.yml" -f "$REPO_DIR/docker-compose.mastodon.yml")
TIMESTAMP="$(date -u +%Y-%m-%dT%H-%M-%SZ)"
SNAPSHOT_DIR="$BACKUP_ROOT/$TIMESTAMP"

log() { echo "[mastodon-backup] $*"; }
die() { echo "[mastodon-backup] ERROR: $*" >&2; exit 1; }

for cmd in docker tar sha256sum find sort awk stat; do
  command -v "$cmd" >/dev/null 2>&1 || die "required command missing: $cmd"
done

[[ -f "$ENV_FILE" ]] || die "missing env file: $ENV_FILE"

mkdir -p "$SNAPSHOT_DIR"

log "Starting backup at $TIMESTAMP"

log "Dumping PostgreSQL (custom format)"
docker compose "${COMPOSE_ARGS[@]}" exec -T mastodon-db \
  pg_dump -U mastodon -d mastodon_production -Fc > "$SNAPSHOT_DIR/mastodon_production.dump"

[[ -s "$SNAPSHOT_DIR/mastodon_production.dump" ]] || die "database dump is empty"

log "Validating database dump format"
docker run --rm -i postgres:14-alpine sh -lc \
  "cat > /tmp/mastodon.dump && pg_restore -l /tmp/mastodon.dump >/dev/null" \
  < "$SNAPSHOT_DIR/mastodon_production.dump"

log "Archiving media files"
docker compose "${COMPOSE_ARGS[@]}" exec -T mastodon-web sh -lc \
  "tar -C /mastodon/public/system -czf - ." > "$SNAPSHOT_DIR/public-system.tar.gz"

[[ -s "$SNAPSHOT_DIR/public-system.tar.gz" ]] || die "media archive is empty"
tar -tzf "$SNAPSHOT_DIR/public-system.tar.gz" >/dev/null

log "Copying environment file"
cp "$ENV_FILE" "$SNAPSHOT_DIR/homelab.env"

cat > "$SNAPSHOT_DIR/manifest.txt" <<MANIFEST
timestamp_utc=$TIMESTAMP
hostname=$(hostname)
local_domain=${MASTODON_LOCAL_DOMAIN:-unknown}
web_domain=${MASTODON_WEB_DOMAIN:-unknown}
backup_root=$BACKUP_ROOT
MANIFEST

(
  cd "$SNAPSHOT_DIR"
  sha256sum mastodon_production.dump public-system.tar.gz homelab.env manifest.txt > SHA256SUMS
)

ln -sfn "$TIMESTAMP" "$BACKUP_ROOT/LATEST"

if [[ "$BACKUP_KEEP_DAYS" =~ ^[0-9]+$ ]]; then
  find "$BACKUP_ROOT" -mindepth 1 -maxdepth 1 -type d -name '20*' -mtime "+$BACKUP_KEEP_DAYS" -print -exec rm -rf {} +
fi

log "Backup complete: $SNAPSHOT_DIR"
ls -lh "$SNAPSHOT_DIR"

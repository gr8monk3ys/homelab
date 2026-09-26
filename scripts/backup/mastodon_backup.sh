#!/usr/bin/env bash
# Local Mastodon backup: Postgres dump (custom format, validated), media archive
# and an .env copy, as a Local backup of the "mastodon" set. offsite_push.sh
# ships it offsite.
set -euo pipefail

# shellcheck source=scripts/lib/local_backup.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/local_backup.sh"
pilab_init mastodon-backup
require_cmds docker tar sha256sum find
[[ -f "$ENV_FILE" ]] || die "missing env file: $ENV_FILE"

local_backup_begin mastodon
out="$LOCAL_BACKUP_DIR"

log "dumping PostgreSQL (custom format)"
compose_mastodon exec -T mastodon-db pg_dump -U mastodon -d mastodon_production -Fc >"$out/mastodon_production.dump" ||
  die "pg_dump failed"
[[ -s "$out/mastodon_production.dump" ]] || die "database dump is empty"
pg_dump_readable mastodon-db "$out/mastodon_production.dump" ||
  die "pg_restore cannot read the fresh dump"

# cache/ is federated media Mastodon re-downloads on demand; it grows without
# bound and would push offsite copies past git hosting limits.
log "archiving local media (remote-media cache excluded)"
compose_mastodon exec -T mastodon-web sh -c "tar -C /mastodon/public/system --exclude=./cache -czf - ." >"$out/public-system.tar.gz" ||
  die "media archive failed"
[[ -s "$out/public-system.tar.gz" ]] || die "media archive is empty"
tar -tzf "$out/public-system.tar.gz" >/dev/null || die "media archive is unreadable"

cp "$ENV_FILE" "$out/homelab.env"
local_backup_commit "local_domain=${MASTODON_LOCAL_DOMAIN:-unknown}" "web_domain=${MASTODON_WEB_DOMAIN:-unknown}"

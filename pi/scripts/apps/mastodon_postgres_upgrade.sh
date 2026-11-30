#!/usr/bin/env bash
# Move Mastodon's database to a new Postgres major version (`make
# mastodon-postgres-upgrade`). A major upgrade can't reuse the data directory,
# so this dumps, starts an empty cluster on the new version and restores:
#
#   1. a fresh Mastodon backup (the safety net, offsite-ready)
#   2. stop web/sidekiq/streaming, so nothing writes during the move
#   3. dump the database and count rows in its key tables
#   4. move mastodon/postgres aside (kept, never deleted) and pin the new
#      version in .env (MASTODON_POSTGRES_TAG)
#   5. start the new cluster, restore, compare the row counts, analyze
#   6. start Mastodon again
#
# Any failure after step 4 puts the old directory and version back and starts
# Mastodon on them. Delete the kept directory once you're happy (it says where).
#
#   scripts/apps/mastodon_postgres_upgrade.sh [--to <postgres image tag>]
set -euo pipefail

# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
pilab_init mastodon-postgres-upgrade
require_cmds docker python3 du df

target="17.11-alpine"
case "${1:-}" in
  --to) target="${2:?--to needs a postgres image tag, e.g. 17.11-alpine}" ;;
  "") ;;
  *) die "usage: mastodon_postgres_upgrade.sh [--to <tag>]" ;;
esac
mastodon_enabled || die "Mastodon is not configured (MASTODON_LOCAL_DOMAIN)"

data="$REPO_DIR/mastodon/postgres"
app_services=(mastodon-web mastodon-sidekiq mastodon-streaming)
tables=(accounts statuses users follows media_attachments)

current_image="$(compose_mastodon config --format json |
  python3 -c 'import json,sys; print(json.load(sys.stdin)["services"]["mastodon-db"]["image"])')"
current="${current_image##*:}"
[[ "${current%%.*}" != "${target%%.*}" ]] || {
  log "already on Postgres ${current%%.*} ($current_image); nothing to do"
  exit 0
}
[[ -d "$data" ]] || die "no database directory at $data"

# The dump and the new cluster both land on this disk next to the old one.
need_kb=$(($(du -sk "$data" | cut -f1) * 2))
free_kb="$(df -Pk "$REPO_DIR/mastodon" | awk 'NR == 2 {print $4}')"
((free_kb > need_kb)) || die "need ~$((need_kb / 1024)) MB free next to $data, have $((free_kb / 1024)) MB"

psql_db() { compose_mastodon exec -T mastodon-db psql -U mastodon -d mastodon_production -XAtqc "$1"; }
row_counts() {
  local t
  for t in "${tables[@]}"; do printf '%s=%s ' "$t" "$(psql_db "select count(*) from $t")"; done
}
wait_ready() {
  local _
  for _ in $(seq 1 60); do
    compose_mastodon exec -T mastodon-db pg_isready -U mastodon -d mastodon_production >/dev/null 2>&1 && return 0
    sleep 2
  done
  return 1
}

log "Postgres ${current%%.*} -> ${target%%.*} ($current -> $target)"
log "step 1/6: fresh Mastodon backup"
bash "$REPO_DIR/scripts/backup/mastodon_backup.sh" || die "backup failed; nothing was changed"

work="$(mktemp -d "$REPO_DIR/mastodon/.pg-upgrade.XXXXXX")"
kept="$data-${current%%.*}-$(date -u +%Y%m%dT%H%M%SZ)"
moved=false
finish() {
  local rc=$?
  if ((rc != 0)) && [[ "$moved" == true ]]; then
    warn "upgrade failed: restoring Postgres $current and its data directory"
    compose_mastodon stop mastodon-db >/dev/null 2>&1 || true
    compose_mastodon rm -f mastodon-db >/dev/null 2>&1 || true
    [[ ! -e "$data" ]] || mv "$data" "$data-failed-${target%%.*}-$(date -u +%Y%m%dT%H%M%SZ)"
    mv "$kept" "$data"
    env_set MASTODON_POSTGRES_TAG "$current"
    compose_mastodon up -d mastodon-db "${app_services[@]}" >/dev/null 2>&1 ||
      warn "could not restart Mastodon: run make up"
  elif ((rc != 0)); then
    compose_mastodon up -d "${app_services[@]}" >/dev/null 2>&1 || warn "could not restart Mastodon: run make up"
  fi
  rm -rf "$work"
  exit "$rc"
}
trap finish EXIT

log "step 2/6: stopping ${app_services[*]}"
compose_mastodon stop "${app_services[@]}"

log "step 3/6: dumping the database"
before="$(row_counts)"
compose_mastodon exec -T mastodon-db pg_dump -U mastodon -d mastodon_production -Fc >"$work/db.dump" ||
  die "pg_dump failed"
pg_dump_readable mastodon-db "$work/db.dump" || die "the dump is unreadable"

log "step 4/6: keeping the old cluster at $kept"
compose_mastodon stop mastodon-db
compose_mastodon rm -f mastodon-db >/dev/null
mv "$data" "$kept"
moved=true
env_set MASTODON_POSTGRES_TAG "$target"

log "step 5/6: restoring into Postgres $target"
compose_mastodon up -d mastodon-db
wait_ready || die "the new database did not become ready"
compose_mastodon exec -T mastodon-db pg_restore -U mastodon -d mastodon_production \
  --no-owner --role=mastodon --exit-on-error <"$work/db.dump" || die "pg_restore failed"
after="$(row_counts)"
[[ "$after" == "$before" ]] || die "row counts differ after restore: before [$before] after [$after]"
compose_mastodon exec -T mastodon-db vacuumdb -U mastodon -d mastodon_production --analyze-in-stages -q ||
  die "analyze failed"

log "step 6/6: starting Mastodon"
compose_mastodon up -d "${app_services[@]}"
log "done: Postgres $target, rows match ($after)"
log "old cluster kept at $kept: delete it once Mastodon has run well for a few days"

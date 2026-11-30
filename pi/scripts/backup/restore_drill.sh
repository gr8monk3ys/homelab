#!/usr/bin/env bash
# Restore drill: fetch the latest offsite copy of a Backup set, verify it end to
# end, and report. With --extract-to DIR the verified payload is kept for a real
# restore (see docs/playbooks/restore-raspberrypi.md).
#
#   scripts/backup/restore_drill.sh secrets|mastodon|appdata [--extract-to DIR]
#
# Checks per set:
#   secrets   .env present and non-empty; .zeroclaw/ present when this host uses zeroclaw
#   mastodon  SHA256SUMS verify; pg_restore (in mastodon-db) can read the DB dump;
#             media archive lists
#   appdata   SHA256SUMS verify; pg_restore (in the *-db containers) can read both
#             DB dumps (docs profile on); every sqlite copy passes integrity_check
# Success is silent unless PI_LAB_RESTORE_DRILL_NOTIFY_SUCCESS=true; failure exits
# non-zero, which the Job runner turns into an Alert.
set -euo pipefail

# shellcheck source=scripts/lib/offsite.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/offsite.sh"

set_name="${1:?usage: restore_drill.sh secrets|mastodon|appdata [--extract-to DIR]}"
shift
keep_dir=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --extract-to)
      keep_dir="${2:?--extract-to needs a directory}"
      shift 2
      ;;
    *) die "unknown argument: $1" ;;
  esac
done
pilab_init "restore-drill-$set_name"

work="$(mktemp -d "${TMPDIR:-/tmp}/pi-lab-drill-XXXXXX")"
trap 'rm -rf "$work"' EXIT
dest="${keep_dir:-$work/payload}"

fetch_report="$(offsite_fetch_latest "$set_name" "$dest")"

# Copies made before the offsite module wrapped the Local backup in a top-level directory.
payload="$dest"
if [[ -z "$(find "$dest" -mindepth 1 -maxdepth 1 -type f -print -quit)" ]]; then
  only_dir="$(find "$dest" -mindepth 1 -maxdepth 1 -type d)"
  [[ "$(printf '%s\n' "$only_dir" | wc -l)" -eq 1 && -n "$only_dir" ]] && payload="$only_dir"
fi

require_files() {
  local f
  for f in "$@"; do
    [[ -s "$payload/$f" ]] || die "restore payload is missing $f"
  done
}

verify_checksums() {
  (cd "$payload" && sha256sum --quiet -c SHA256SUMS) || die "SHA256SUMS verification failed"
}

details=()
case "$set_name" in
  secrets)
    require_files .env
    if [[ -d "$HOME/.zeroclaw" && ! -d "$payload/.zeroclaw" ]]; then
      die "restore payload is missing .zeroclaw/"
    fi
    details+=("env_keys=$(awk -F= 'NF>1 && $1 !~ /^[[:space:]]*#/ {c++} END {print c+0}' "$payload/.env")")
    details+=("files=$(find "$payload" -type f | wc -l | tr -d ' ')")
    ;;
  mastodon)
    require_files mastodon_production.dump public-system.tar.gz homelab.env SHA256SUMS
    verify_checksums
    pg_dump_readable mastodon-db "$payload/mastodon_production.dump" ||
      die "pg_restore cannot read mastodon_production.dump"
    tar -tzf "$payload/public-system.tar.gz" >/dev/null || die "media archive is unreadable"
    details+=("db_dump_bytes=$(stat -c %s "$payload/mastodon_production.dump")")
    details+=("media_archive_bytes=$(stat -c %s "$payload/public-system.tar.gz")")
    ;;
  appdata)
    require_files SHA256SUMS
    verify_checksums
    # The database dumps belong to the docs profile. With it off, a copy holds
    # none (or old ones this host has no database image to read with).
    if profile_enabled docs; then
      require_files nextcloud.dump paperless.dump
      for db in nextcloud paperless; do
        pg_dump_readable "$db-db" "$payload/$db.dump" || die "pg_restore cannot read $db.dump"
      done
    else
      details+=("db_dumps=not checked (docs profile off)")
    fi
    for db in "$payload"/*.sqlite3 "$payload"/*.sqlite "$payload"/*.db; do
      [[ -f "$db" ]] || continue
      result="$(python3 -c 'import sqlite3,sys; print(sqlite3.connect(sys.argv[1]).execute("PRAGMA integrity_check").fetchone()[0])' "$db")"
      [[ "$result" == ok ]] || die "$(basename "$db") integrity_check: $result"
      details+=("$(basename "$db")=ok")
    done
    [[ -z "$(kv_get skipped "$(cat "$payload/manifest.txt" 2>/dev/null)")" ]] ||
      details+=("skipped=$(kv_get skipped "$(cat "$payload/manifest.txt")")")
    ;;
  *) die "unknown backup set: $set_name" ;;
esac

report="$(printf '%s\n' "restore_drill=ok" "$fetch_report" "${details[@]}")"
echo "$report"
[[ -n "$keep_dir" ]] && log "verified payload kept in $keep_dir"

notify_success="${PI_LAB_RESTORE_DRILL_NOTIFY_SUCCESS:-false}"
[[ "$set_name" == mastodon ]] && notify_success="${MASTODON_RESTORE_DRILL_NOTIFY_SUCCESS:-$notify_success}"
if [[ "$notify_success" == true ]]; then
  notify "pi-lab restore drill ok: $set_name" default "white_check_mark,lock" "$report" || true
fi

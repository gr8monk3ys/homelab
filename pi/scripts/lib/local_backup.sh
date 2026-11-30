# shellcheck shell=bash
# Local backup module: the lifecycle of a Local backup of one Backup set on the Pi.
#
#   source "$(dirname "${BASH_SOURCE[0]}")/../lib/local_backup.sh"   # also loads common.sh
#
# Interface:
#   local_backup_begin <set>           create <root>/<UTC stamp>/ and set LOCAL_BACKUP_DIR.
#                                      Owns the EXIT trap: an unfinished backup directory
#                                      is removed however the script ends.
#   local_backup_commit [key=value]... write manifest.txt (+ the given lines) and SHA256SUMS
#                                      over every file, point <root>/LATEST at it, rotate
#                                      backups older than the set's retention.
#   local_backup_latest <set>          path of the newest complete backup; "" when none
#   local_backup_age_hours <set>       hours since the newest complete backup; -1 when none
#
# Sets: appdata, mastodon; root and retention come from the Backup set table
# (backup_sets.sh: local_root, local_keep_days).
# Only LATEST ever marks a backup complete, so readers (offsite_push, monitors) never
# see a backup that is still being written.

# shellcheck source=scripts/lib/backup_sets.sh
source "$(dirname "${BASH_SOURCE[0]}")/backup_sets.sh"

local_backup_begin() {
  _LOCAL_BACKUP_SET="$1"
  backup_set "$1" local_root >/dev/null
  _LOCAL_BACKUP_ROOT="$(backup_set "$1" local_root)"
  _LOCAL_BACKUP_STAMP="$(utc_stamp)"
  LOCAL_BACKUP_DIR="$_LOCAL_BACKUP_ROOT/$_LOCAL_BACKUP_STAMP"
  umask 077
  mkdir -p "$LOCAL_BACKUP_DIR" || die "cannot create $LOCAL_BACKUP_DIR"
  trap '[[ -f "$LOCAL_BACKUP_DIR/SHA256SUMS" ]] || rm -rf "$LOCAL_BACKUP_DIR"' EXIT
  log "starting $_LOCAL_BACKUP_SET backup in $LOCAL_BACKUP_DIR"
}

local_backup_commit() {
  local keep sums line
  [[ -n "${LOCAL_BACKUP_DIR:-}" ]] || die "local_backup_commit without local_backup_begin"
  {
    echo "timestamp_utc=$_LOCAL_BACKUP_STAMP"
    echo "hostname=$(hostname)"
    echo "set=$_LOCAL_BACKUP_SET"
    echo "contents=$(find "$LOCAL_BACKUP_DIR" -maxdepth 1 -type f -printf '%f ' | sed 's/ $//')"
    for line in "$@"; do echo "$line"; done
  } >"$LOCAL_BACKUP_DIR/manifest.txt"
  sums="$(cd "$LOCAL_BACKUP_DIR" && find . -maxdepth 1 -type f -printf '%P\n' | sort | xargs sha256sum)" ||
    die "checksumming $LOCAL_BACKUP_DIR failed"
  printf '%s\n' "$sums" >"$LOCAL_BACKUP_DIR/SHA256SUMS"

  ln -sfn "$_LOCAL_BACKUP_STAMP" "$_LOCAL_BACKUP_ROOT/LATEST"
  keep="$(backup_set "$_LOCAL_BACKUP_SET" local_keep_days)"
  if [[ "$keep" =~ ^[0-9]+$ ]]; then
    find "$_LOCAL_BACKUP_ROOT" -mindepth 1 -maxdepth 1 -type d -name '20*' -mtime "+$keep" \
      ! -name "$_LOCAL_BACKUP_STAMP" -exec rm -rf {} +
  fi
  log "backup complete: $LOCAL_BACKUP_DIR ($(du -sh "$LOCAL_BACKUP_DIR" | cut -f1))"
}

local_backup_latest() {
  local root
  backup_set "$1" local_root >/dev/null
  root="$(backup_set "$1" local_root)"
  [[ -L "$root/LATEST" && -d "$root/LATEST/" ]] || return 0
  (cd "$root/LATEST/" && pwd -P)
}

local_backup_age_hours() {
  local latest
  latest="$(local_backup_latest "$1")"
  if [[ -z "$latest" ]]; then
    echo -1
  else
    age_hours "$(stat -c %Y "$latest")"
  fi
}

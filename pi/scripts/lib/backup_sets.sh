# shellcheck shell=bash
# Backup set table: every per-set setting in one place. Adding a Backup set means
# adding its rows here (plus its validator in scripts/backup/restore_drill.sh).
#
#   backup_set <set> <field>
#
# Fields (all overridable from .env; defaults shown in .env.example):
#   offsite_dir        directory on the backup branch
#   offsite_prefix     archive file-name prefix
#   offsite_keep_days  offsite retention
#   offsite_latest     name of the LATEST pointer file
#   offsite_branch     backup branch
#   local_root         Local backup root   (appdata, mastodon only)
#   local_keep_days    Local retention     (appdata, mastodon only)

# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

BACKUP_SETS=(secrets appdata mastodon)

backup_set() {
  local set="$1" field="$2" host keep="${PI_LAB_BACKUP_KEEP_DAYS:-30}"
  host="$(host_short)"
  case "$set:$field" in
    secrets:offsite_dir) echo "${PI_LAB_BACKUP_SUBDIR:-secure-backups/$host}" ;;
    appdata:offsite_dir) echo "${APPDATA_OFFSITE_SUBDIR:-secure-backups/$host/appdata}" ;;
    mastodon:offsite_dir) echo "${MASTODON_OFFSITE_SUBDIR:-secure-backups/$host/mastodon}" ;;
    secrets:offsite_prefix) echo "${PI_LAB_BACKUP_ARCHIVE_PREFIX:-pi-sensitive}" ;;
    appdata:offsite_prefix) echo "${APPDATA_BACKUP_ARCHIVE_PREFIX:-appdata-sensitive}" ;;
    mastodon:offsite_prefix) echo "${MASTODON_BACKUP_ARCHIVE_PREFIX:-mastodon-sensitive}" ;;
    secrets:offsite_keep_days) echo "$keep" ;;
    appdata:offsite_keep_days) echo "${APPDATA_OFFSITE_KEEP_DAYS:-$keep}" ;;
    mastodon:offsite_keep_days) echo "${MASTODON_OFFSITE_KEEP_DAYS:-$keep}" ;;
    secrets:offsite_latest) echo "LATEST.txt" ;;
    appdata:offsite_latest | mastodon:offsite_latest) echo "LATEST-$set.txt" ;;
    mastodon:offsite_branch) echo "${MASTODON_BACKUP_BRANCH:-${PI_LAB_BACKUP_BRANCH:-secure-backups}}" ;;
    secrets:offsite_branch | appdata:offsite_branch) echo "${PI_LAB_BACKUP_BRANCH:-secure-backups}" ;;
    appdata:local_root) echo "${APPDATA_BACKUP_DIR:-$HOME/.local/state/appdata-backups}" ;;
    mastodon:local_root) echo "${MASTODON_BACKUP_DIR:-$HOME/.local/state/mastodon-backups}" ;;
    appdata:local_keep_days) echo "${APPDATA_BACKUP_KEEP_DAYS:-14}" ;;
    mastodon:local_keep_days) echo "${MASTODON_BACKUP_KEEP_DAYS:-14}" ;;
    secrets:local_*) die "the secrets set has no Local backup" ;;
    *) die "unknown backup set or field: $set $field (sets: ${BACKUP_SETS[*]})" ;;
  esac
}

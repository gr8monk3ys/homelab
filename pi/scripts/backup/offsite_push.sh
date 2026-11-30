#!/usr/bin/env bash
# Publish the newest complete local backup of a Backup set as its offsite copy.
#   scripts/backup/offsite_push.sh mastodon|appdata
# "Complete" means the directory the local backup's LATEST symlink points at: the
# symlink moves only after a backup finishes, so a running backup is never shipped.
set -euo pipefail

# shellcheck source=scripts/lib/offsite.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/offsite.sh"
# shellcheck source=scripts/lib/local_backup.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/local_backup.sh"

set_name="${1:?usage: offsite_push.sh mastodon|appdata}"
pilab_init "$set_name-offsite"

latest="$(local_backup_latest "$set_name")"
[[ -n "$latest" ]] || die "no complete local $set_name backup (LATEST missing)"
offsite_put "$set_name" "$latest" "$(basename "$latest")"

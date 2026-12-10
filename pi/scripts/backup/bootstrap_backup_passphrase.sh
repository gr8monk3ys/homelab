#!/usr/bin/env bash
# Generate PI_LAB_BACKUP_PASSPHRASE in .env when it is missing or still the
# .env.example placeholder. Never overwrites a real passphrase.
set -euo pipefail

# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
pilab_init backup-passphrase
require_cmds openssl

[[ -f "$ENV_FILE" ]] || die "missing env file: $ENV_FILE (cp .env.example .env first)"

if ! is_placeholder "$(env_get PI_LAB_BACKUP_PASSPHRASE)"; then
  log "PI_LAB_BACKUP_PASSPHRASE already set in $ENV_FILE"
  exit 0
fi

env_set PI_LAB_BACKUP_PASSPHRASE "$(openssl rand -base64 48 | tr -d '\n/+=')"

log "PI_LAB_BACKUP_PASSPHRASE written to $ENV_FILE"
log "Store it in your password manager now: without it the offsite copies cannot be decrypted."

#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="${REPO_DIR:-$(cd "$SCRIPT_DIR/../.." && pwd)}"
ENV_FILE="${ENV_FILE:-$REPO_DIR/.env}"

if [[ ! -f "$ENV_FILE" ]]; then
  echo "missing env file: $ENV_FILE" >&2
  exit 1
fi

if grep -q '^PI_LAB_BACKUP_PASSPHRASE=' "$ENV_FILE"; then
  echo "PI_LAB_BACKUP_PASSPHRASE already set in $ENV_FILE"
  exit 0
fi

if ! command -v openssl >/dev/null 2>&1; then
  echo "openssl is required to generate a backup passphrase" >&2
  exit 1
fi

passphrase="$(openssl rand -base64 48 | tr -d '\n')"

{
  echo
  echo "# Encrypted offsite backup settings"
  echo "PI_LAB_BACKUP_PASSPHRASE=${passphrase}"
  echo "PI_LAB_BACKUP_BRANCH=secure-backups"
  echo "PI_LAB_BACKUP_KEEP_DAYS=30"
} >> "$ENV_FILE"

chmod 600 "$ENV_FILE" || true

echo "PI_LAB_BACKUP_PASSPHRASE added to $ENV_FILE"
echo "Store this passphrase in your password manager or keychain before rotating it."

#!/usr/bin/env bash
set -euo pipefail

PI_HOST="${PI_HOST:-pi}"
ssh "$PI_HOST" 'REPO_DIR="$HOME/homelab" "$HOME/homelab/scripts/backup/restore_drill_local.sh"'

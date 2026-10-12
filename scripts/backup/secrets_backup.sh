#!/usr/bin/env bash
# Secrets backup: stage every file that cannot be regenerated and publish an
# encrypted offsite copy of them (Backup set "secrets").
#
# Staged layout (paths relative to the repo, plus ~/.zeroclaw when present):
#   .env  wireguard/server  wireguard/wg_confs  crowdsec credentials
#   n8n/config (n8n's credential encryption key)  Nextcloud config.php (secret,
#   passwordsalt)  Syncthing identity (cert/key: losing them re-pairs every device)
#   *arr config.xml (API keys, settings)  .zeroclaw/
# Add more with PI_LAB_SECRETS_EXTRA_PATHS="path/one path/two" (repo-relative).
set -euo pipefail
umask 077

# shellcheck source=scripts/lib/offsite.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/offsite.sh"
pilab_init secrets-backup

[[ -f "$REPO_DIR/.env" ]] || die "missing $REPO_DIR/.env"

paths=(
  .env
  wireguard/server
  wireguard/wg_confs
  crowdsec/config/local_api_credentials.yaml
  crowdsec/config/online_api_credentials.yaml
  n8n/config
  nextcloud/data/config/config.php
  syncthing/config/config.xml
  syncthing/config/cert.pem
  syncthing/config/key.pem
  sonarr/config.xml
  radarr/config.xml
  lidarr/config.xml
  prowlarr/config.xml
)
read -r -a extra <<<"${PI_LAB_SECRETS_EXTRA_PATHS:-}"
paths+=("${extra[@]}")

stage="$(mktemp -d "${TMPDIR:-/tmp}/pi-lab-secrets-XXXXXX")"
trap 'rm -rf "$stage"' EXIT

included=()
unreadable=()
for path in "${paths[@]}"; do
  parent="$REPO_DIR/$(dirname "$path")"
  if [[ ! -e "$REPO_DIR/$path" ]]; then
    # A parent we can't traverse hides whether the file exists at all.
    [[ -d "$parent" && ! -x "$parent" ]] && unreadable+=("$path")
    continue
  fi
  mkdir -p "$stage/$(dirname "$path")"
  if cp -a "$REPO_DIR/$path" "$stage/$path" 2>/dev/null; then
    included+=("$path")
  else
    unreadable+=("$path")
  fi
done
if ((${#unreadable[@]} > 0)); then
  warn "not readable, missing from this copy: ${unreadable[*]}"
  alert_once secrets-unreadable "pi-lab backup gap" default "warning,lock" \
    "The secrets backup could not read: ${unreadable[*]}. Grant read access with: make harden"
else
  alert_clear secrets-unreadable
fi
if [[ -d "$HOME/.zeroclaw" ]]; then
  cp -a "$HOME/.zeroclaw" "$stage/.zeroclaw"
  included+=(.zeroclaw)
fi

offsite_put secrets "$stage" "$(printf '%s\n' "${included[@]}" | paste -sd+ -)"

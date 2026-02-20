#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="${REPO_DIR:-$(cd "$SCRIPT_DIR/../.." && pwd)}"
HOSTNAME_STR="$(hostname -s 2>/dev/null || hostname)"

if [[ ! -d "$REPO_DIR/.git" ]]; then
  echo "missing repo: $REPO_DIR" >&2
  exit 1
fi

if [[ ! -f "$REPO_DIR/.env" ]]; then
  echo "missing file: $REPO_DIR/.env" >&2
  exit 1
fi

if [[ ! -x "$REPO_DIR/scripts/backup/decrypt_sensitive_backup.sh" ]]; then
  echo "missing executable: $REPO_DIR/scripts/backup/decrypt_sensitive_backup.sh" >&2
  exit 1
fi

for cmd in git sha256sum; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    echo "required command missing: $cmd" >&2
    exit 1
  fi
done

set -a
# shellcheck disable=SC1091
source "$REPO_DIR/.env"
set +a

BACKUP_BRANCH="${PI_LAB_BACKUP_BRANCH:-secure-backups}"
BACKUP_REPO_DIR="${PI_LAB_BACKUP_REPO_DIR:-$HOME/homelab-secure-backups}"
BACKUP_SUBDIR="${PI_LAB_BACKUP_SUBDIR:-secure-backups/${HOSTNAME_STR}}"

if [[ -z "${PI_LAB_BACKUP_PASSPHRASE:-}" ]]; then
  echo "PI_LAB_BACKUP_PASSPHRASE is required in $REPO_DIR/.env" >&2
  exit 1
fi

REMOTE_URL="$(git -C "$REPO_DIR" remote get-url origin)"
if [[ ! -d "$BACKUP_REPO_DIR/.git" ]]; then
  git clone --branch "$BACKUP_BRANCH" --single-branch "$REMOTE_URL" "$BACKUP_REPO_DIR" >/dev/null
else
  git -C "$BACKUP_REPO_DIR" fetch origin "$BACKUP_BRANCH" >/dev/null 2>&1 || true
  if git -C "$BACKUP_REPO_DIR" show-ref --verify --quiet "refs/remotes/origin/$BACKUP_BRANCH"; then
    git -C "$BACKUP_REPO_DIR" checkout -B "$BACKUP_BRANCH" "origin/$BACKUP_BRANCH" >/dev/null
  else
    echo "missing remote branch: $BACKUP_BRANCH" >&2
    exit 1
  fi
fi

BACKUP_DIR="$BACKUP_REPO_DIR/$BACKUP_SUBDIR"
LATEST_PATH="$BACKUP_DIR/LATEST.txt"

if [[ ! -f "$LATEST_PATH" ]]; then
  echo "missing latest pointer: $LATEST_PATH" >&2
  exit 1
fi

LATEST_FILE="$(awk -F= '/^file=/{print $2}' "$LATEST_PATH")"
CHECKSUM_FILE="$(awk -F= '/^checksum=/{print $2}' "$LATEST_PATH")"

if [[ -z "$LATEST_FILE" || -z "$CHECKSUM_FILE" ]]; then
  echo "invalid LATEST.txt in $LATEST_PATH" >&2
  exit 1
fi

BACKUP_PATH="$BACKUP_DIR/$LATEST_FILE"
CHECKSUM_PATH="$BACKUP_DIR/$CHECKSUM_FILE"

if [[ ! -f "$BACKUP_PATH" || ! -f "$CHECKSUM_PATH" ]]; then
  echo "missing backup artifact or checksum in $BACKUP_DIR" >&2
  exit 1
fi

EXPECTED_SHA="$(awk '{print $1}' "$CHECKSUM_PATH")"
ACTUAL_SHA="$(sha256sum "$BACKUP_PATH" | awk '{print $1}')"
if [[ "$EXPECTED_SHA" != "$ACTUAL_SHA" ]]; then
  echo "checksum mismatch: $BACKUP_PATH" >&2
  exit 1
fi

DRILL_DIR="$(mktemp -d /tmp/pi-restore-drill-XXXXXX)"
ARCHIVE_OUT="$DRILL_DIR/restore.tar.gz"
EXTRACT_DIR="$DRILL_DIR/extracted"
cleanup() {
  rm -rf "$DRILL_DIR"
}
trap cleanup EXIT

"$REPO_DIR/scripts/backup/decrypt_sensitive_backup.sh" \
  "$BACKUP_PATH" \
  --output "$ARCHIVE_OUT" \
  --extract "$EXTRACT_DIR" >/dev/null
unset PI_LAB_BACKUP_PASSPHRASE || true

if [[ ! -f "$EXTRACT_DIR/.env" || ! -d "$EXTRACT_DIR/.zeroclaw" ]]; then
  echo "restore drill payload is missing expected files" >&2
  exit 1
fi

ENV_KEY_COUNT="$(awk -F= 'NF>0 && $1 !~ /^#/ {c++} END {print c+0}' "$EXTRACT_DIR/.env")"
ZEROCLAW_FILE_COUNT="$(find "$EXTRACT_DIR/.zeroclaw" -type f | wc -l | tr -d ' ')"

echo "restore_drill=ok"
echo "host=$HOSTNAME_STR"
echo "backup_branch=$BACKUP_BRANCH"
echo "backup_file=$LATEST_FILE"
echo "checksum=ok"
echo "env_key_count=$ENV_KEY_COUNT"
echo "zeroclaw_file_count=$ZEROCLAW_FILE_COUNT"
echo "zeroclaw_sample:"
find "$EXTRACT_DIR/.zeroclaw" -maxdepth 2 -type f | sed -n '1,6p' | sed 's|^|  |'
echo "cleanup=done"

#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="${REPO_DIR:-$(cd "$SCRIPT_DIR/../.." && pwd)}"
HOSTNAME_STR="$(hostname -s 2>/dev/null || hostname)"

if [[ ! -f "$REPO_DIR/.env" ]]; then
  echo "missing file: $REPO_DIR/.env" >&2
  exit 1
fi

set -a
# shellcheck disable=SC1091
source "$REPO_DIR/.env"
set +a

BACKUP_BRANCH="${MASTODON_BACKUP_BRANCH:-${PI_LAB_BACKUP_BRANCH:-secure-backups}}"
BACKUP_REPO_DIR="${PI_LAB_BACKUP_REPO_DIR:-$HOME/homelab-secure-backups}"
BACKUP_SUBDIR="${MASTODON_OFFSITE_SUBDIR:-secure-backups/${HOSTNAME_STR}/mastodon}"
PASSPHRASE="${PI_LAB_BACKUP_PASSPHRASE:-}"

if [[ -z "$PASSPHRASE" ]]; then
  echo "PI_LAB_BACKUP_PASSPHRASE is required in $REPO_DIR/.env" >&2
  exit 1
fi

for cmd in git gpg sha256sum tar docker awk; do
  command -v "$cmd" >/dev/null 2>&1 || { echo "required command missing: $cmd" >&2; exit 1; }
done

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
LATEST_PATH="$BACKUP_DIR/LATEST-mastodon.txt"

if [[ ! -f "$LATEST_PATH" ]]; then
  echo "missing latest pointer: $LATEST_PATH" >&2
  exit 1
fi

FORMAT="$(awk -F= '/^format=/{print $2}' "$LATEST_PATH")"
CHECKSUM_FILE="$(awk -F= '/^checksum=/{print $2}' "$LATEST_PATH")"
SOURCE_SNAPSHOT="$(awk -F= '/^source_snapshot=/{print $2}' "$LATEST_PATH")"
PARTS_CSV="$(awk -F= '/^parts=/{print $2}' "$LATEST_PATH")"
LEGACY_FILE="$(awk -F= '/^file=/{print $2}' "$LATEST_PATH")"

if [[ -z "$CHECKSUM_FILE" ]]; then
  echo "invalid LATEST-mastodon.txt in $LATEST_PATH (missing checksum)" >&2
  exit 1
fi

CHECKSUM_PATH="$BACKUP_DIR/$CHECKSUM_FILE"
[[ -f "$CHECKSUM_PATH" ]] || { echo "missing checksum: $CHECKSUM_PATH" >&2; exit 1; }

DRILL_DIR="$(mktemp -d /tmp/mastodon-restore-drill-XXXXXX)"
ARCHIVE_OUT="$DRILL_DIR/mastodon.tar.gz"
EXTRACT_DIR="$DRILL_DIR/extracted"
MERGED_ENCRYPTED="$DRILL_DIR/mastodon.encrypted.gpg"
cleanup() {
  rm -rf "$DRILL_DIR"
}
trap cleanup EXIT

mkdir -p "$EXTRACT_DIR"

if [[ -n "$PARTS_CSV" ]]; then
  IFS=',' read -r -a part_names <<< "$PARTS_CSV"
  : > "$MERGED_ENCRYPTED"
  for part_name in "${part_names[@]}"; do
    part_path="$BACKUP_DIR/$part_name"
    [[ -f "$part_path" ]] || { echo "missing chunk: $part_path" >&2; exit 1; }
    cat "$part_path" >> "$MERGED_ENCRYPTED"
  done
else
  if [[ -z "$LEGACY_FILE" ]]; then
    echo "invalid LATEST-mastodon.txt: neither parts nor legacy file present" >&2
    exit 1
  fi
  legacy_path="$BACKUP_DIR/$LEGACY_FILE"
  [[ -f "$legacy_path" ]] || { echo "missing legacy backup file: $legacy_path" >&2; exit 1; }
  cp "$legacy_path" "$MERGED_ENCRYPTED"
fi

EXPECTED_SHA="$(awk '{print $1}' "$CHECKSUM_PATH")"
ACTUAL_SHA="$(sha256sum "$MERGED_ENCRYPTED" | awk '{print $1}')"
if [[ "$EXPECTED_SHA" != "$ACTUAL_SHA" ]]; then
  echo "checksum mismatch for reconstructed encrypted backup" >&2
  exit 1
fi

printf '%s' "$PASSPHRASE" \
  | gpg --batch --yes --pinentry-mode loopback --passphrase-fd 0 \
      --decrypt --output "$ARCHIVE_OUT" "$MERGED_ENCRYPTED" >/dev/null

tar -xzf "$ARCHIVE_OUT" -C "$EXTRACT_DIR"

snapshot_dir=""
if [[ -n "$SOURCE_SNAPSHOT" && -d "$EXTRACT_DIR/$SOURCE_SNAPSHOT" ]]; then
  snapshot_dir="$EXTRACT_DIR/$SOURCE_SNAPSHOT"
else
  snapshot_dir="$(find "$EXTRACT_DIR" -mindepth 1 -maxdepth 1 -type d | head -n 1 || true)"
fi

if [[ -z "$snapshot_dir" || ! -d "$snapshot_dir" ]]; then
  echo "snapshot directory missing after extract" >&2
  exit 1
fi

for required in mastodon_production.dump public-system.tar.gz homelab.env SHA256SUMS; do
  [[ -f "$snapshot_dir/$required" ]] || { echo "missing required file: $snapshot_dir/$required" >&2; exit 1; }
done

# Validate dump and media archive readability.
docker run --rm -i postgres:14-alpine sh -lc \
  "cat > /tmp/mastodon.dump && pg_restore -l /tmp/mastodon.dump >/dev/null" \
  < "$snapshot_dir/mastodon_production.dump"

tar -tzf "$snapshot_dir/public-system.tar.gz" >/dev/null

env_key_count="$(awk -F= 'NF>0 && $1 !~ /^#/ {c++} END {print c+0}' "$snapshot_dir/homelab.env")"
media_size_bytes="$(stat -c %s "$snapshot_dir/public-system.tar.gz")"
db_size_bytes="$(stat -c %s "$snapshot_dir/mastodon_production.dump")"

echo "mastodon_restore_drill=ok"
echo "host=$HOSTNAME_STR"
echo "backup_branch=$BACKUP_BRANCH"
echo "backup_ref=${FORMAT:-legacy}"
echo "source_snapshot=$(basename "$snapshot_dir")"
echo "checksum=ok"
echo "env_key_count=$env_key_count"
echo "db_dump_bytes=$db_size_bytes"
echo "media_archive_bytes=$media_size_bytes"
echo "cleanup=done"

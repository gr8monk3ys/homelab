#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="${REPO_DIR:-$(cd "$SCRIPT_DIR/../.." && pwd)}"

if [[ -f "$REPO_DIR/.env" ]]; then
  set -a
  # shellcheck disable=SC1091
  source "$REPO_DIR/.env"
  set +a
fi

HOSTNAME_STR="$(hostname -s 2>/dev/null || hostname)"
TIMESTAMP="$(date -u +%Y-%m-%dT%H-%M-%SZ)"
TIMESTAMP_ISO="$(date -u +%Y-%m-%dT%H:%M:%SZ)"

BACKUP_ROOT="${MASTODON_BACKUP_DIR:-$HOME/.local/state/mastodon-backups}"
BACKUP_BRANCH="${MASTODON_BACKUP_BRANCH:-${PI_LAB_BACKUP_BRANCH:-secure-backups}}"
BACKUP_KEEP_DAYS="${MASTODON_OFFSITE_KEEP_DAYS:-30}"
BACKUP_REPO_DIR="${PI_LAB_BACKUP_REPO_DIR:-$HOME/homelab-secure-backups}"
BACKUP_SUBDIR="${MASTODON_OFFSITE_SUBDIR:-secure-backups/${HOSTNAME_STR}/mastodon}"
WORK_DIR="${PI_LAB_BACKUP_WORK_DIR:-$HOME/.local/state/pi-lab/backup-work}"
ARCHIVE_PREFIX="${MASTODON_BACKUP_ARCHIVE_PREFIX:-mastodon-sensitive}"
CHUNK_SIZE="${MASTODON_OFFSITE_CHUNK_SIZE:-90m}"
PASSPHRASE="${PI_LAB_BACKUP_PASSPHRASE:-}"

if [[ -z "$PASSPHRASE" ]]; then
  echo "PI_LAB_BACKUP_PASSPHRASE is required in $REPO_DIR/.env" >&2
  exit 1
fi

for cmd in gpg tar git sha256sum find sort basename split awk sed; do
  command -v "$cmd" >/dev/null 2>&1 || { echo "required command missing: $cmd" >&2; exit 1; }
done

latest_snapshot="$(find "$BACKUP_ROOT" -mindepth 1 -maxdepth 1 -type d -name '20*' | sort | tail -n 1 || true)"
if [[ -z "$latest_snapshot" ]]; then
  echo "no mastodon backup snapshot found in $BACKUP_ROOT" >&2
  exit 1
fi

snapshot_name="$(basename "$latest_snapshot")"

mkdir -p "$WORK_DIR"
archive_stem="${ARCHIVE_PREFIX}-${TIMESTAMP}.tar.gz.gpg"
ARCHIVE_PATH="$WORK_DIR/${ARCHIVE_PREFIX}-${TIMESTAMP}.tar.gz"
ENCRYPTED_PATH="$WORK_DIR/$archive_stem"
CHECKSUM_FILE="${archive_stem}.sha256"
CHECKSUM_PATH="$WORK_DIR/$CHECKSUM_FILE"

# Archive latest mastodon snapshot directory.
tar -C "$BACKUP_ROOT" -czf "$ARCHIVE_PATH" "$snapshot_name"

printf '%s' "$PASSPHRASE" \
  | gpg --batch --yes --pinentry-mode loopback --passphrase-fd 0 \
      --symmetric --cipher-algo AES256 \
      --output "$ENCRYPTED_PATH" "$ARCHIVE_PATH"

sha256sum "$ENCRYPTED_PATH" > "$CHECKSUM_PATH"
rm -f "$ARCHIVE_PATH"

# Split encrypted artifact into <=100MB chunks for GitHub compatibility.
part_prefix="$WORK_DIR/${archive_stem}.part."
split -b "$CHUNK_SIZE" -d -a 3 "$ENCRYPTED_PATH" "$part_prefix"

part_names=()
for part_path in "${part_prefix}"*; do
  [[ -f "$part_path" ]] || continue
  part_names+=("$(basename "$part_path")")
done

if (( ${#part_names[@]} == 0 )); then
  echo "failed to create chunked parts for $ENCRYPTED_PATH" >&2
  exit 1
fi

# IFS is set only inside this subshell; the parent shell's IFS is untouched.
parts_csv="$(IFS=,; echo "${part_names[*]}")" # nosemgrep: bash.lang.security.ifs-tampering.ifs-tampering

REMOTE_URL="$(git -C "$REPO_DIR" remote get-url origin)"
if [[ ! -d "$BACKUP_REPO_DIR/.git" ]]; then
  git clone "$REMOTE_URL" "$BACKUP_REPO_DIR"
fi

cd "$BACKUP_REPO_DIR"
git fetch origin "$BACKUP_BRANCH" >/dev/null 2>&1 || true
if git show-ref --verify --quiet "refs/remotes/origin/$BACKUP_BRANCH"; then
  git checkout -B "$BACKUP_BRANCH" "origin/$BACKUP_BRANCH" >/dev/null 2>&1
else
  git checkout --orphan "$BACKUP_BRANCH" >/dev/null 2>&1
  git rm -rf . >/dev/null 2>&1 || true
fi

mkdir -p "$BACKUP_SUBDIR"
cp "$CHECKSUM_PATH" "$BACKUP_SUBDIR/$CHECKSUM_FILE"
for part_path in "${part_prefix}"*; do
  [[ -f "$part_path" ]] || continue
  cp "$part_path" "$BACKUP_SUBDIR/"
done

latest_file="$BACKUP_SUBDIR/LATEST-mastodon.txt"
cat > "$latest_file" <<LATEST
format=chunked-v1
checksum=$CHECKSUM_FILE
parts=$parts_csv
timestamp=$TIMESTAMP_ISO
host=$HOSTNAME_STR
source_snapshot=$snapshot_name
LATEST

if [[ "$BACKUP_KEEP_DAYS" =~ ^[0-9]+$ ]]; then
  while IFS= read -r old_checksum; do
    [[ -n "$old_checksum" ]] || continue
    base_name="$(basename "$old_checksum" .sha256)"
    rm -f "$BACKUP_SUBDIR/${base_name}.part."*
    rm -f "$old_checksum"
  done < <(find "$BACKUP_SUBDIR" -maxdepth 1 -type f -name 'mastodon-sensitive-*.tar.gz.gpg.sha256' -mtime "+$BACKUP_KEEP_DAYS")
fi

git add "$BACKUP_SUBDIR"
if ! git diff --cached --quiet; then
  git commit -m "chore(backup): ${HOSTNAME_STR} mastodon encrypted backup ${TIMESTAMP}" >/dev/null
  git push origin "$BACKUP_BRANCH" >/dev/null
fi

rm -f "$ENCRYPTED_PATH" "$CHECKSUM_PATH"
rm -f "${part_prefix}"*

echo "offsite_mastodon_backup=ok"
echo "branch=$BACKUP_BRANCH"
echo "host=$HOSTNAME_STR"
echo "timestamp=$TIMESTAMP_ISO"
echo "source_snapshot=$snapshot_name"
echo "parts_count=${#part_names[@]}"

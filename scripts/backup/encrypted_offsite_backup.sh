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

BACKUP_BRANCH="${PI_LAB_BACKUP_BRANCH:-secure-backups}"
BACKUP_KEEP_DAYS="${PI_LAB_BACKUP_KEEP_DAYS:-30}"
BACKUP_REPO_DIR="${PI_LAB_BACKUP_REPO_DIR:-$HOME/homelab-secure-backups}"
BACKUP_SUBDIR="${PI_LAB_BACKUP_SUBDIR:-secure-backups/${HOSTNAME_STR}}"
WORK_DIR="${PI_LAB_BACKUP_WORK_DIR:-$HOME/.local/state/pi-lab/backup-work}"
ARCHIVE_PREFIX="${PI_LAB_BACKUP_ARCHIVE_PREFIX:-pi-sensitive}"
PASSPHRASE="${PI_LAB_BACKUP_PASSPHRASE:-}"

if [[ -z "$PASSPHRASE" ]]; then
  echo "PI_LAB_BACKUP_PASSPHRASE is required in $REPO_DIR/.env" >&2
  exit 1
fi

for cmd in gpg tar git sha256sum; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    echo "required command missing: $cmd" >&2
    exit 1
  fi
done

if [[ ! -d "$HOME/.zeroclaw" ]]; then
  echo "missing directory: $HOME/.zeroclaw" >&2
  exit 1
fi

if [[ ! -f "$REPO_DIR/.env" ]]; then
  echo "missing file: $REPO_DIR/.env" >&2
  exit 1
fi

mkdir -p "$WORK_DIR"
ARCHIVE_PATH="$WORK_DIR/${ARCHIVE_PREFIX}-${TIMESTAMP}.tar.gz"
ENCRYPTED_PATH="$WORK_DIR/${ARCHIVE_PREFIX}-${TIMESTAMP}.tar.gz.gpg"
CHECKSUM_PATH="$ENCRYPTED_PATH.sha256"

# Archive only sensitive runtime config/state: zeroclaw home and homelab .env
tar -czf "$ARCHIVE_PATH" \
  -C "$HOME" .zeroclaw \
  -C "$REPO_DIR" .env

# Symmetric AES256 encryption via gpg; passphrase is supplied over stdin.
printf '%s' "$PASSPHRASE" \
  | gpg --batch --yes --pinentry-mode loopback --passphrase-fd 0 \
      --symmetric --cipher-algo AES256 \
      --output "$ENCRYPTED_PATH" "$ARCHIVE_PATH"

sha256sum "$ENCRYPTED_PATH" > "$CHECKSUM_PATH"
rm -f "$ARCHIVE_PATH"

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
cp "$ENCRYPTED_PATH" "$BACKUP_SUBDIR/"
cp "$CHECKSUM_PATH" "$BACKUP_SUBDIR/"

latest_file="$BACKUP_SUBDIR/LATEST.txt"
cat > "$latest_file" <<LATEST
file=$(basename "$ENCRYPTED_PATH")
checksum=$(basename "$CHECKSUM_PATH")
timestamp=$TIMESTAMP
host=$HOSTNAME_STR
LATEST

if [[ "$BACKUP_KEEP_DAYS" =~ ^[0-9]+$ ]]; then
  while IFS= read -r old_file; do
    [[ -n "$old_file" ]] || continue
    rm -f "$old_file" "$old_file.sha256"
  done < <(find "$BACKUP_SUBDIR" -maxdepth 1 -type f -name '*.tar.gz.gpg' -mtime "+$BACKUP_KEEP_DAYS")
fi

git add "$BACKUP_SUBDIR"
if ! git diff --cached --quiet; then
  git commit -m "chore(backup): ${HOSTNAME_STR} sensitive backup ${TIMESTAMP}" >/dev/null
  git push origin "$BACKUP_BRANCH" >/dev/null
fi

rm -f "$ENCRYPTED_PATH" "$CHECKSUM_PATH"
echo "backup completed: branch=$BACKUP_BRANCH host=$HOSTNAME_STR timestamp=$TIMESTAMP"

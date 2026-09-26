#!/usr/bin/env bash
set -euo pipefail

usage() {
  cat <<USAGE
Usage: $(basename "$0") <backup-file.gpg> [--extract DIR] [--output FILE]

Decrypts one single-file offsite copy (the pre-chunking format). For current
chunked copies use scripts/backup/restore_drill.sh <set> --extract-to DIR.
Passphrase is read from PI_LAB_BACKUP_PASSPHRASE if set, otherwise prompted.
USAGE
}

if [[ $# -lt 1 ]]; then
  usage
  exit 1
fi

INPUT_PATH="$1"
shift
EXTRACT_DIR=""
OUTPUT_PATH=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --extract)
      EXTRACT_DIR="$2"
      shift 2
      ;;
    --output)
      OUTPUT_PATH="$2"
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "unknown argument: $1" >&2
      usage
      exit 1
      ;;
  esac
done

if [[ ! -f "$INPUT_PATH" ]]; then
  echo "backup file not found: $INPUT_PATH" >&2
  exit 1
fi

if ! command -v gpg >/dev/null 2>&1; then
  echo "gpg is required" >&2
  exit 1
fi

passphrase="${PI_LAB_BACKUP_PASSPHRASE:-}"
if [[ -z "$passphrase" ]]; then
  read -r -s -p "Backup passphrase: " passphrase
  echo
fi

if [[ -z "$OUTPUT_PATH" ]]; then
  OUTPUT_PATH="${INPUT_PATH%.gpg}"
fi

printf '%s' "$passphrase" \
  | gpg --batch --yes --pinentry-mode loopback --passphrase-fd 0 \
      --output "$OUTPUT_PATH" --decrypt "$INPUT_PATH"

if [[ -n "$EXTRACT_DIR" ]]; then
  mkdir -p "$EXTRACT_DIR"
  tar -xzf "$OUTPUT_PATH" -C "$EXTRACT_DIR"
  echo "decrypted and extracted to: $EXTRACT_DIR"
else
  echo "decrypted archive: $OUTPUT_PATH"
fi

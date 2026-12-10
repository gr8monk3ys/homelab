#!/usr/bin/env bash
# init.sh — bring a fresh Raspberry Pi (64-bit Raspberry Pi OS, 8 GB) up to a
# running pi-lab. Safe to re-run: every step is idempotent.
#
#   curl -fsSL https://raw.githubusercontent.com/gr8monk3ys/pi-lab/main/init.sh | bash
#   # or: git clone git@github.com:gr8monk3ys/pi-lab.git ~/homelab && ~/homelab/init.sh
#
# Steps: prerequisites (git, make, curl, Docker) -> clone/update ~/homelab ->
# `make env` -> pause for you to fill .env -> `make bootstrap` (hardening, stack,
# automation). Manual follow-ups: docs/playbooks/first-boot.md.
set -euo pipefail

REPO_URL="${PI_LAB_REPO_URL:-git@github.com:gr8monk3ys/pi-lab.git}"
HOMELAB_DIR="${HOMELAB_DIR:-$HOME/homelab}"
say() { printf '\033[0;34m[init]\033[0m %s\n' "$*"; }
die() {
  printf '\033[0;31m[init]\033[0m %s\n' "$*" >&2
  exit 1
}

[[ "$(id -u)" -ne 0 ]] || die "run as your normal user (sudo is used where needed)"

say "prerequisites"
missing=()
for cmd in git make curl gpg openssl python3 jq; do
  command -v "$cmd" >/dev/null 2>&1 || missing+=("$cmd")
done
if ((${#missing[@]} > 0)); then
  missing=("${missing[@]/#gpg/gnupg}")
  sudo apt-get update -qq && sudo apt-get install -y -qq "${missing[@]}"
fi
if ! command -v docker >/dev/null 2>&1; then
  say "installing Docker (get.docker.com)"
  curl -fsSL https://get.docker.com | sudo sh
  sudo usermod -aG docker "$(id -un)"
  die "Docker installed; log out and back in (docker group), then re-run init.sh"
fi
docker compose version >/dev/null 2>&1 || die "Docker Compose plugin missing (apt-get install docker-compose-plugin)"

if [[ -d "$HOMELAB_DIR/.git" && -f "$HOMELAB_DIR/.env" ]]; then
  # Already deployed: a Deploy, not a plain pull, so runtime files that leave git
  # (e.g. n8n/config, n8n's encryption key) survive. update.sh restarts the stack.
  say "updating $HOMELAB_DIR"
  git -C "$HOMELAB_DIR" fetch -q origin
  git -C "$HOMELAB_DIR" show origin/main:scripts/ops/update.sh | REPO_DIR="$HOMELAB_DIR" bash
elif [[ -d "$HOMELAB_DIR/.git" ]]; then
  # Cloned but never deployed (no .env): nothing runtime to keep yet.
  say "updating $HOMELAB_DIR"
  git -C "$HOMELAB_DIR" pull -q --ff-only
else
  say "cloning into $HOMELAB_DIR"
  git clone "$REPO_URL" "$HOMELAB_DIR"
fi
cd "$HOMELAB_DIR"

make -s env
# Placeholders that must be real before the stack starts. Mastodon's are filled
# later by `make mastodon-quickstart`, only if you run Mastodon.
placeholders() { grep -E '^[A-Z0-9_]+=(base64:)?change-me' .env | grep -v '^MASTODON_' | cut -d= -f1 | xargs; }
if [[ -n "$(placeholders)" ]]; then
  say "fill in these values in $HOMELAB_DIR/.env, then press Enter: $(placeholders)"
  read -r _ </dev/tty
  [[ -z "$(placeholders)" ]] || die "placeholders remain in .env: $(placeholders)"
fi

make -s bootstrap
say "done — dashboard: http://$(hostname -I | awk '{print $1}'):3000"

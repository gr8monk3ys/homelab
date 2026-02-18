#!/usr/bin/env bash
# init.sh — Bootstrap gr8monk3ys/pi-lab homelab on a fresh Raspberry Pi
# Usage: curl -fsSL https://raw.githubusercontent.com/gr8monk3ys/pi-lab/main/init.sh | bash
# Or clone first: git clone git@github.com:gr8monk3ys/pi-lab.git ~/homelab && ~/homelab/init.sh

set -euo pipefail

REPO="git@github.com:gr8monk3ys/pi-lab.git"
HOMELAB_DIR="$HOME/homelab"
BLUE='\033[0;34m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; RED='\033[0;31m'; NC='\033[0m'

info()    { echo -e "${BLUE}[init]${NC} $*"; }
success() { echo -e "${GREEN}[ok]${NC} $*"; }
warn()    { echo -e "${YELLOW}[warn]${NC} $*"; }
die()     { echo -e "${RED}[error]${NC} $*" >&2; exit 1; }

# ── 1. Prerequisites ───────────────────────────────────────────────────────────
info "Checking prerequisites..."
for cmd in git docker curl; do
  command -v "$cmd" &>/dev/null || die "'$cmd' not found. Install it first."
done
docker compose version &>/dev/null || die "Docker Compose plugin not found."
success "Prerequisites OK"

# ── 2. Clone repo if not already present ──────────────────────────────────────
if [[ -d "$HOMELAB_DIR/.git" ]]; then
  info "Repo already present at $HOMELAB_DIR, pulling latest..."
  git -C "$HOMELAB_DIR" pull --ff-only
else
  info "Cloning pi-lab repo..."
  git clone "$REPO" "$HOMELAB_DIR"
fi
success "Repo ready at $HOMELAB_DIR"

cd "$HOMELAB_DIR"

# ── 3. .env setup ─────────────────────────────────────────────────────────────
if [[ -f .env ]]; then
  warn ".env already exists, skipping. Edit manually if needed."
else
  info "Creating .env from .env.example..."
  cp .env.example .env
  warn "IMPORTANT: Edit ~/homelab/.env and fill in real secrets before continuing!"
  warn "Run: nano ~/homelab/.env"
  read -rp "Press Enter once .env is filled in..."
fi

# ── 4. SSH hardening ──────────────────────────────────────────────────────────
info "Setting up SSH hardening..."
SSH_CONF="/etc/ssh/sshd_config.d/hardening.conf"
if [[ -f "$SSH_CONF" ]]; then
  warn "SSH hardening already applied, skipping."
else
  sudo tee "$SSH_CONF" > /dev/null << 'EOF'
Port 2222
PasswordAuthentication no
PubkeyAuthentication yes
AuthorizedKeysFile .ssh/authorized_keys
MaxAuthTries 3
LoginGraceTime 30
PermitRootLogin no
AllowUsers gr8monk3ys
EOF
  sudo sshd -t && sudo systemctl restart ssh
  success "SSH hardened (port 2222, key-only auth)"
  warn "Future SSH: ssh -p 2222 gr8monk3ys@<pi-ip>"
fi

# ── 5. UFW firewall ───────────────────────────────────────────────────────────
info "Setting up UFW firewall..."
if ! command -v ufw &>/dev/null; then
  sudo apt-get install -y ufw
fi
sudo ufw --force reset
sudo ufw default deny incoming
sudo ufw default allow outgoing
sudo ufw allow from 172.16.0.0/24 to any port 2222 proto tcp comment 'SSH LAN only'
sudo ufw allow from 172.16.0.0/24 to any port 81   proto tcp comment 'NPM admin LAN only'
sudo ufw allow 53/tcp  comment 'Pihole DNS'
sudo ufw allow 53/udp  comment 'Pihole DNS'
sudo ufw allow 80/tcp  comment 'NPM HTTP'
sudo ufw allow 443/tcp comment 'NPM HTTPS'
sudo ufw allow 51820/udp comment 'WireGuard'
sudo ufw allow 6881/tcp  comment 'qBittorrent P2P'
sudo ufw allow 6881/udp  comment 'qBittorrent P2P'
sudo ufw allow 22000/tcp comment 'Syncthing transfer'
sudo ufw allow 21027/udp comment 'Syncthing discovery'
sudo ufw --force enable
success "UFW firewall enabled"

# ── 6. acme.sh (TLS certs) ────────────────────────────────────────────────────
info "Checking acme.sh..."
if [[ ! -f "$HOME/.acme.sh/acme.sh" ]]; then
  info "Installing acme.sh..."
  curl -fsSL https://get.acme.sh | sh -s email=admin@lscaturchio.xyz
  source "$HOME/.acme.sh/acme.sh.env"
fi
success "acme.sh ready — set CF_Token and run cert issuance after DNS propagates"

# ── 7. Start Docker services ──────────────────────────────────────────────────
info "Starting Docker services..."
docker compose up -d
success "Docker services started"

# ── 8. Daily git auto-commit cron ─────────────────────────────────────────────
info "Setting up daily auto-commit cron..."
CRON_JOB='0 2 * * * cd ~/homelab && git add -A && git diff --cached --quiet || git commit -m "auto: $(date +%F)" && git push >> ~/homelab/.git/cron.log 2>&1'
if crontab -l 2>/dev/null | grep -q 'auto:'; then
  warn "Auto-commit cron already set up, skipping."
else
  (crontab -l 2>/dev/null; echo "$CRON_JOB") | crontab -
  success "Auto-commit cron installed"
fi

echo ""
success "══════════════════════════════════════════"
success " Homelab init complete!"
success "══════════════════════════════════════════"
echo ""
info "Next steps:"
echo "  1. NPM admin:     http://$(hostname -I | awk '{print $1}'):81"
echo "  2. TLS certs:     CF_Token=<token> ~/.acme.sh/acme.sh --issue --dns dns_cf \\"
echo "                      -d lscaturchio.xyz -d '*.lscaturchio.xyz' --server letsencrypt"
echo "  3. Services:      docker compose ps"
echo ""

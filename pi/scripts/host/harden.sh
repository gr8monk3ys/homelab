#!/usr/bin/env bash
# Host hardening and SD-card-friendly tuning for the Pi. Idempotent: every step
# checks before it changes anything, and nothing is reset.
#
#   scripts/host/harden.sh            (run as the admin user; uses sudo)
#
#   SSH      key-only, no root, AllowUsers <you>, on SSH_PORT (default: the port
#            sshd uses now, so nothing moves unless you ask). Skipped when
#            /etc/ssh/sshd_config.d/pi-lab.conf (or the older hardening.conf)
#            exists. Keep a second session open the first time.
#   UFW      default deny inbound; allow SSH and the NPM admin UI from LAN_SUBNET
#            (default: the subnet of the Pi's default-route interface) and from
#            the address you are connected from right now, plus the public ports
#            this stack serves. NOTE: Docker-published ports bypass UFW; LAN-only
#            exposure of the app ports relies on your router.
#   journald cap at 200M so logs don't wear the SD card.
#   backups  read ACLs for you on the app files the backup jobs copy but the
#            containers own (grafana uid 472, www-data, ...), so they are not
#            skipped every night.
set -euo pipefail

# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
pilab_init harden
require_cmds sudo

current_ssh_port="$(sudo sshd -T 2>/dev/null | awk '$1=="port"{print $2; exit}' || true)"
ssh_port="${SSH_PORT:-${current_ssh_port:-22}}"
detected_subnet="$(ip -o -4 route show default 2>/dev/null | awk '{print $5; exit}' |
  xargs -r -I{} ip -o -4 route show dev {} scope link 2>/dev/null | awk '{print $1; exit}' || true)"
lan_subnet="${LAN_SUBNET:-$detected_subnet}"
[[ -n "$lan_subnet" ]] || die "could not detect the LAN subnet; set LAN_SUBNET (e.g. 192.168.1.0/24) in .env"
client_ip="${SSH_CONNECTION:-}"
client_ip="${client_ip%% *}"
admin_user="${SUDO_USER:-$(id -un)}"
log "ssh port $ssh_port, LAN $lan_subnet${client_ip:+, current client $client_ip}"

# ── SSH ──────────────────────────────────────────────────────────────────────
if [[ -f /etc/ssh/sshd_config.d/pi-lab.conf || -f /etc/ssh/sshd_config.d/hardening.conf ]]; then
  log "ssh: already hardened, leaving it alone"
elif [[ ! -s "$HOME/.ssh/authorized_keys" ]]; then
  warn "ssh: ~/.ssh/authorized_keys is empty; not disabling passwords (you would be locked out)"
else
  sudo tee /etc/ssh/sshd_config.d/pi-lab.conf >/dev/null <<SSHD
Port $ssh_port
PasswordAuthentication no
KbdInteractiveAuthentication no
PubkeyAuthentication yes
PermitRootLogin no
MaxAuthTries 3
LoginGraceTime 30
AllowUsers $admin_user
SSHD
  sudo sshd -t
  sudo systemctl reload ssh
  log "ssh: key-only on port $ssh_port for $admin_user"
fi

# ── UFW ──────────────────────────────────────────────────────────────────────
command -v ufw >/dev/null 2>&1 || sudo apt-get install -y ufw
sudo ufw default deny incoming >/dev/null
sudo ufw default allow outgoing >/dev/null
allow() { sudo ufw allow "$@" >/dev/null; }
allow from "$lan_subnet" to any port "$ssh_port" proto tcp comment 'SSH (LAN)'
# Never lock out the session running this script.
[[ -z "$client_ip" ]] || allow from "$client_ip" to any port "$ssh_port" proto tcp comment 'SSH (current admin)'
allow from "$lan_subnet" to any port 81 proto tcp comment 'NPM admin (LAN)'
allow 53 comment 'DNS (Pi-hole)'
allow 80/tcp comment 'HTTP (NPM)'
allow 443/tcp comment 'HTTPS (NPM)'
allow 51820/udp comment 'WireGuard'
allow 6881 comment 'qBittorrent peers'
allow 22000 comment 'Syncthing transfer'
allow 21027/udp comment 'Syncthing discovery'
sudo ufw --force enable >/dev/null
log "ufw: enabled"

# ── journald ─────────────────────────────────────────────────────────────────
conf=/etc/systemd/journald.conf.d/pi-lab.conf
if [[ ! -f "$conf" ]]; then
  sudo mkdir -p "$(dirname "$conf")"
  printf '[Journal]\nSystemMaxUse=200M\n' | sudo tee "$conf" >/dev/null
  sudo systemctl restart systemd-journald
  log "journald: capped at 200M"
fi

# ── Backup read access ───────────────────────────────────────────────────────
command -v setfacl >/dev/null 2>&1 || sudo apt-get install -y acl
for path in grafana uptime-kuma npm/data vaultwarden nextcloud/data/config \
  syncthing/config sonarr radarr lidarr prowlarr n8n; do
  target="$REPO_DIR/$path"
  sudo test -e "$target" || continue
  # Existing files readable now; files the apps create later inherit it (default ACL).
  sudo setfacl -R -m "u:$admin_user:rX" "$target"
  sudo find "$target" -type d -exec setfacl -m "d:u:$admin_user:rX" {} +
done
log "backups: read ACLs for $admin_user on app data"

# ── Legacy cleanup ───────────────────────────────────────────────────────────
# Older init.sh installed a cron job that ran `git add -A && git push` on main.
if crontab -l 2>/dev/null | grep -q 'git commit -m "auto:'; then
  crontab -l | grep -v 'git commit -m "auto:' | crontab -
  log "cron: removed the legacy auto-commit job"
fi

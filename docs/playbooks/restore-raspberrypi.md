# Restore Playbook: Raspberry Pi + ZeroClaw

This playbook rebuilds the Pi-lab host and restores the ZeroClaw runtime baseline.

## 1. Base OS Preparation

1. Flash Raspberry Pi OS / Debian-based image.
2. Boot and create user `gr8monk3ys`.
3. Ensure network connectivity.
4. Install required packages:

```bash
sudo apt-get update
sudo apt-get install -y git curl docker.io docker-compose-plugin
sudo usermod -aG docker "$USER"
```

Re-login after adding docker group.

## 2. Clone and Bootstrap Pi-Lab

```bash
git clone https://github.com/gr8monk3ys/pi-lab.git ~/homelab
cd ~/homelab
cp .env.example .env
# fill in secret values in .env
./init.sh
```

## 3. Restore ZeroClaw Runtime

### Install Rust + ZeroClaw

```bash
curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh -s -- -y
source "$HOME/.cargo/env"

cd ~
if [ ! -d zeroclaw/.git ]; then
  git clone --depth 1 https://github.com/zeroclaw-labs/zeroclaw.git
fi
cd zeroclaw
./bootstrap.sh --install-rust
```

### Configure ZeroClaw

- Provider: `openrouter`
- Model: `openrouter/auto`
- Telegram: configure bot token and allowlist your user ID
- Gateway host/port: `127.0.0.1:3011`

Verify:

```bash
zeroclaw doctor
zeroclaw channel doctor
```

### Install ZeroClaw daemon service

```bash
zeroclaw service install
zeroclaw service start
zeroclaw service status
```

## 4. Restore Encrypted Secret Backup (Optional but Recommended)

Encrypted backups are stored in branch `secure-backups` under:

`secure-backups/<hostname>/pi-sensitive-<timestamp>.tar.gz.gpg`

On a trusted machine with the backup passphrase:

```bash
git clone --branch secure-backups --single-branch https://github.com/gr8monk3ys/pi-lab.git ~/pi-lab-secure-backups
cd ~/homelab
export PI_LAB_BACKUP_PASSPHRASE='<your-passphrase>'
./scripts/backup/decrypt_sensitive_backup.sh \
  ~/pi-lab-secure-backups/secure-backups/raspberrypi/<backup-file>.tar.gz.gpg \
  --extract /tmp/pi-restore

# Review before applying:
ls -la /tmp/pi-restore
```

## 5. Re-enable Pi-Lab Automation

```bash
cd ~/homelab
./scripts/backup/bootstrap_backup_passphrase.sh
./scripts/install_automation.sh
systemctl --user list-timers --all | grep -E 'pi-state-snapshot|zeroclaw-health|pi-secrets-backup|pi-restore-drill'
```

## 6. Validation Checklist

```bash
# Docker stack
cd ~/homelab && docker compose ps

# ZeroClaw runtime
zeroclaw service status
zeroclaw doctor
zeroclaw channel doctor

# Snapshot capture
~/homelab/scripts/ops/capture_pi_state.sh
ls -la ~/homelab/snapshots/raspberrypi/latest

# Secret backup trigger
systemctl --user start pi-secrets-backup.service
systemctl --user status pi-secrets-backup.service --no-pager -n 40

# Restore drill trigger
systemctl --user start pi-restore-drill.service
systemctl --user status pi-restore-drill.service --no-pager -n 40

# Restore drill from laptop (if ssh alias `pi` exists)
make -C ~/code/pi-lab ops-restore-drill
```

## 7. Optional SSH Convenience (from your laptop)

Add this host alias to `~/.ssh/config`:

```sshconfig
Host pi
  HostName 172.16.0.20
  User gr8monk3ys
  Port 2222
  IdentityFile ~/.ssh/id_ed25519
```

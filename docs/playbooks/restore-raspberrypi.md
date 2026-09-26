# Restore playbook: rebuild the Pi from scratch

Use this after SD-card death, theft, or a botched upgrade. You need:

- the GitHub repos (this one, plus the backup remote if it is separate)
- the **backup passphrase** from your password manager
- a new SD card flashed with 64-bit Raspberry Pi OS (Debian 13 "trixie"),
  with your user created and your SSH key installed

## 1. Base system and repo

```bash
curl -fsSL https://raw.githubusercontent.com/gr8monk3ys/pi-lab/main/init.sh | bash
```

When `init.sh` pauses to let you fill in `.env`, **don't** type the secrets by
hand. Restore them instead (step 2), then press Enter.

## 2. Restore the secrets set

```bash
cd ~/homelab
echo "PI_LAB_BACKUP_PASSPHRASE=<from your password manager>" >> .env
# If backups go to a separate repo:
echo "PI_LAB_BACKUP_REMOTE=git@github.com:<you>/<backup-repo>.git" >> .env

# Offsite copies live under secure-backups/<hostname>/. If the new Pi has a
# different hostname than the old one, point the sets at the old directory:
#   echo "PI_LAB_BACKUP_SUBDIR=secure-backups/<old-hostname>" >> .env
#   echo "APPDATA_OFFSITE_SUBDIR=secure-backups/<old-hostname>/appdata" >> .env
#   echo "MASTODON_OFFSITE_SUBDIR=secure-backups/<old-hostname>/mastodon" >> .env
# (simplest: give the new Pi the old hostname before restoring).

scripts/backup/restore_drill.sh secrets --extract-to /tmp/restore-secrets
ls -la /tmp/restore-secrets        # review before copying anything back
```

Copy back what you need, keeping owners and modes:

```bash
cp -a /tmp/restore-secrets/.env .
cp -a /tmp/restore-secrets/wireguard/{server,wg_confs} wireguard/
cp -a /tmp/restore-secrets/crowdsec/config/*_credentials.yaml crowdsec/config/ 2>/dev/null || true
mkdir -p n8n && cp -a /tmp/restore-secrets/n8n/config n8n/
cp -a /tmp/restore-secrets/syncthing/config/{config.xml,cert.pem,key.pem} syncthing/config/ 2>/dev/null || true
for app in sonarr radarr lidarr prowlarr; do cp -a "/tmp/restore-secrets/$app/config.xml" "$app/" 2>/dev/null || true; done
# nextcloud/data/config/config.php: copy back once the Nextcloud volume exists (step 3)
[ -d /tmp/restore-secrets/.zeroclaw ] && cp -a /tmp/restore-secrets/.zeroclaw ~/
rm -rf /tmp/restore-secrets
```

Then continue `init.sh` (press Enter), or run `make bootstrap`.

## 3. Restore app data (Nextcloud, Paperless, Vaultwarden)

The containers must exist but be idle:

```bash
make up && docker compose stop nextcloud paperless vaultwarden
scripts/backup/restore_drill.sh appdata --extract-to /tmp/restore-appdata

# Postgres dumps (custom format)
for db in nextcloud paperless; do
  docker exec -i "$db-db" pg_restore -U "$db" -d "$db" --clean --if-exists --no-owner \
    < "/tmp/restore-appdata/$db.dump"
done

# Vaultwarden: database + attachments/keys
cp /tmp/restore-appdata/vaultwarden-db.sqlite3 vaultwarden/db.sqlite3
tar -xzf /tmp/restore-appdata/vaultwarden-data.tar.gz -C vaultwarden/

# Hand-built app config kept in sqlite (stop each app before copying its db back)
docker compose stop npm grafana uptime-kuma
cp /tmp/restore-appdata/npm-database.sqlite npm/data/database.sqlite
cp /tmp/restore-appdata/grafana.db grafana/grafana.db
cp /tmp/restore-appdata/uptime-kuma.db uptime-kuma/kuma.db
docker compose start npm grafana uptime-kuma

docker compose start nextcloud paperless vaultwarden
rm -rf /tmp/restore-appdata
```

Nextcloud user files and Paperless documents are **not** in these backups
(see README). Restore them from wherever you keep them (Syncthing peer, USB
disk) into `nextcloud/data` and `paperless/media` before starting the apps.

## 4. Restore Mastodon (if you run it)

```bash
docker compose -f docker-compose.yml -f docker-compose.mastodon.yml up -d mastodon-db mastodon-redis
scripts/backup/restore_drill.sh mastodon --extract-to /tmp/restore-mastodon
docker exec -i mastodon-db pg_restore -U mastodon -d mastodon_production --clean --if-exists --no-owner \
  < /tmp/restore-mastodon/mastodon_production.dump
mkdir -p mastodon/public-system && tar -xzf /tmp/restore-mastodon/public-system.tar.gz -C mastodon/public-system
make mastodon-up
# The remote-media cache is not in backups; re-fetch what recent timelines show.
scripts/ops/stack.sh exec mastodon-web bin/tootctl media refresh --days 14 --force
scripts/ops/stack.sh exec mastodon-web bin/tootctl accounts refresh --all
```

## 5. ZeroClaw (if you run it)

```bash
curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh -s -- -y && source "$HOME/.cargo/env"
git clone --depth 1 https://github.com/zeroclaw-labs/zeroclaw.git ~/zeroclaw && cd ~/zeroclaw && ./bootstrap.sh --install-rust
zeroclaw service install && zeroclaw service start
zeroclaw doctor && zeroclaw channel doctor     # config came back with ~/.zeroclaw
```

## 6. Automation and verification

```bash
cd ~/homelab
make automation                    # re-detects the mastodon/zeroclaw groups
make status                        # containers healthy, timers scheduled
make restore-drill SET=appdata     # backups still round-trip from the new host
```

Finish with [first-boot.md](first-boot.md) steps 2–5 for anything not restored
(TLS, proxy hosts, phones).

## Older copies

Copies made before the offsite module (a single `*.tar.gz.gpg` per backup) are
still read by `restore_drill.sh`. To decrypt a specific historical file by hand:

```bash
git clone --branch secure-backups --single-branch <backup-remote> /tmp/backups
scripts/backup/decrypt_sensitive_backup.sh /tmp/backups/secure-backups/<host>/<file>.tar.gz.gpg --extract /tmp/old
```

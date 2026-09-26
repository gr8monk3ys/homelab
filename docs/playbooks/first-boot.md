# First boot: what `make bootstrap` can't do for you

After `init.sh` (or `make bootstrap`) finishes, the stack is running and the
jobs are scheduled. These steps need a human.

## 1. Save the backup passphrase

```bash
grep ^PI_LAB_BACKUP_PASSPHRASE= ~/homelab/.env
```

Put it in your password manager now. Without it, no offsite copy can be
restored. Then point `PI_LAB_BACKUP_REMOTE` at a **private** repository and run
`make backup`.

## 2. TLS and proxy hosts

1. Point `*.DOMAIN` at your public IP (or use the Cloudflare tunnel for public
   services).
2. `make tls ACME_DNS_PROVIDER=dns_cf` with your provider's credentials in the
   environment (`CF_Token=...` for Cloudflare, `EPIK_SIGNATURE=...` for Epik).
   Any [acme.sh DNS API](https://github.com/acmesh-official/acme.sh/wiki/dnsapi)
   works.
3. NPM admin (`http://LAN_IP:81`) → SSL Certificates → Add → Custom: upload
   `npm/letsencrypt/live/DOMAIN/fullchain.pem` and `privkey.pem`, and note the
   certificate's id.
4. `make tls ACME_DNS_PROVIDER=dns_cf NPM_CERT_ID=<id>`: renewals now install
   straight into NPM and reload nginx.
5. Add proxy hosts: `vault`, `cloud`, `paper`, `n8n`, `jellyfin`, `grafana` and
   `home` → their containers. Every app here has its own login; keep them
   LAN/VPN-only rather than exposing them to the internet.

## 3. First logins

| App | Where | Note |
| --- | --- | --- |
| Pi-hole | `http://LAN_IP:8053/admin` | `PIHOLE_WEBPASSWORD` |
| Grafana | `:3003` | `admin` / `GRAFANA_ADMIN_PASSWORD`; add Prometheus `http://prometheus:9090` as a data source |
| Uptime Kuma | `:3001` | Create the admin user, then add checks |
| Nextcloud | `:8081` | `admin` / `NEXTCLOUD_ADMIN_PASSWORD` |
| n8n | `:5678` | Create the owner account on first visit (n8n has no env-set login) |
| Vaultwarden | `:8080` | Sign-ups are disabled: invite yourself from `/admin`, or allow sign-ups briefly |
| \*arr, Jellyfin | see the Homepage dashboard | Copy each API key into `.env` (`HOMEPAGE_*_KEY`), then `make up` |

## 4. Phones on ntfy and WireGuard

- ntfy app → subscribe to `http://LAN_IP:2586/pi-lab-alerts` (on the VPN when
  away).
- WireGuard: `docker exec wireguard /app/show-peer phone` shows the QR code.
  Set `WG_SERVERURL` to your public DNS name first.

## 5. Point the LAN at Pi-hole

Set your router's DHCP DNS server to `LAN_IP`.

## 6. Verify

```bash
make status            # every container Up/healthy, timers scheduled
make restore-drill     # proves backups decrypt
make check             # config and scripts validate
```

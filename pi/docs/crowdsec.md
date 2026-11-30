# CrowdSec on the Pi

## What is wired up

The `crowdsec` service in `docker-compose.yml`:

- Parses host logs (`/var/log/auth.log`, `/var/log/syslog`) for SSH brute
  force etc. (`crowdsecurity/linux`, `crowdsecurity/sshd`).
- Parses the Nginx Proxy Manager access logs mounted from `./npm/data/logs`
  (`proxy-host-*_access.log`, `fallback_access.log`) with the
  `crowdsecurity/nginx`, `crowdsecurity/base-http-scenarios` and
  `crowdsecurity/http-cve` collections. See `crowdsec/config/acquis.yaml`.
- Publishes its local API (LAPI) on `127.0.0.1:8181` and metrics on
  `127.0.0.1:6060` — loopback only, not reachable from the LAN.

Useful commands:

```bash
docker exec crowdsec cscli metrics            # confirm logs are being read
docker exec crowdsec cscli decisions list     # current bans
docker exec crowdsec cscli collections list
```

## Detection vs. remediation

CrowdSec only *detects* by itself. Without a **bouncer** nothing is blocked.
No bouncer container is shipped in the compose file because bouncers need an
API key generated against the running LAPI. Two sensible options:

### Option 1 — host firewall bouncer (recommended, blocks everything)

Installs on the Pi itself and inserts nftables/iptables rules, so bans apply
to SSH, NPM and every published port.

```bash
# on the Pi
curl -s https://install.crowdsec.net | sudo sh          # adds the apt repo
sudo apt install crowdsec-firewall-bouncer-iptables     # or -nftables

# generate an API key from the containerized LAPI
docker exec crowdsec cscli bouncers add pi-firewall-bouncer
# -> prints an API key

# point the bouncer at the container's LAPI (loopback-published port)
sudo nano /etc/crowdsec/bouncers/crowdsec-firewall-bouncer.yaml
#   api_url: http://127.0.0.1:8181/
#   api_key: <the key from above>

sudo systemctl enable --now crowdsec-firewall-bouncer
docker exec crowdsec cscli bouncers list   # should show it as active
```

Caveat: Docker publishes ports via its own DOCKER nat chains, which are
evaluated before INPUT. The iptables bouncer inserts into the DOCKER-USER
chain when `iptables_chains` includes it — make sure the bouncer config's
`iptables_chains` lists `DOCKER-USER` (default configs do) so bans also apply
to containerized services like NPM.

### Option 2 — NPM OpenResty/Lua bouncer (blocks only proxied HTTP)

The [crowdsec-nginx-bouncer](https://github.com/crowdsecurity/cs-nginx-bouncer)
has an OpenResty flavor that can run inside NPM. It only protects vhosts that
NPM proxies (not SSH, not directly-published ports), and it must be
re-installed whenever the NPM image is recreated, so it is more fragile in
this setup. If you want it anyway:

```bash
docker exec crowdsec cscli bouncers add npm-bouncer   # get an API key
# then follow the cs-nginx-bouncer OpenResty install inside the npm container,
# with API_URL=http://crowdsec:8080/ (container-to-container over the
# homelab network) and the key from above.
```

Option 1 is the better fit here: one bouncer, everything covered, survives
container recreation.

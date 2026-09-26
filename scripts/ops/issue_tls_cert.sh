#!/usr/bin/env bash
# Issue (and set up auto-renewal of) a wildcard certificate for DOMAIN with
# acme.sh DNS-01, installed where Nginx Proxy Manager reads it.
#
#   ACME_DNS_PROVIDER=dns_cf CF_Token=... scripts/ops/issue_tls_cert.sh [npm-cert-id]
#   ACME_DNS_PROVIDER=dns_epik EPIK_SIGNATURE=... scripts/ops/issue_tls_cert.sh [npm-cert-id]
#
# First run: omit npm-cert-id. The files land in npm/letsencrypt/live/DOMAIN;
# upload them once in NPM (SSL Certificates > Add > Custom) and note the numeric
# id NPM gives the certificate. Re-run with that id: acme.sh then installs every
# renewal straight into npm/data/custom_ssl/npm-<id>/ and reloads nginx, so
# renewals take effect without touching the UI.
set -euo pipefail

# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
pilab_init tls
acme="$HOME/.acme.sh/acme.sh"

provider="${ACME_DNS_PROVIDER:?set ACME_DNS_PROVIDER, e.g. dns_cf (Cloudflare) or dns_epik}"
domain="${DOMAIN:?DOMAIN must be set in .env}"
cert_id="${1:-}"

if [[ ! -x "$acme" ]]; then
  log "installing acme.sh"
  curl -fsSL https://get.acme.sh | sh -s email="${ACME_EMAIL:-admin@$domain}"
fi

"$acme" --issue --dns "$provider" -d "$domain" -d "*.$domain" --server letsencrypt ||
  [[ $? -eq 2 ]] # 2 = already issued and not due for renewal

if [[ -n "$cert_id" ]]; then
  dest="$REPO_DIR/npm/data/custom_ssl/npm-$cert_id"
  [[ -d "$dest" ]] || die "no NPM custom certificate $cert_id at $dest"
else
  dest="$REPO_DIR/npm/letsencrypt/live/$domain"
  mkdir -p "$dest"
fi

"$acme" --install-cert -d "$domain" \
  --key-file "$dest/privkey.pem" \
  --fullchain-file "$dest/fullchain.pem" \
  --reloadcmd "docker exec npm nginx -s reload"

if [[ -z "$cert_id" ]]; then
  log "certificate in $dest"
  log "upload fullchain.pem + privkey.pem in NPM once, then re-run with the NPM certificate id"
else
  log "renewals now install into $dest and reload NPM automatically"
fi

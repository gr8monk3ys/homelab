#!/bin/bash
# Run this script once you have your Epik API Signature
# Usage: bash ~/homelab/setup-tls-certs.sh YOUR_EPIK_SIGNATURE
set -e

EPIK_SIGNATURE="${1:?Usage: $0 <epik_api_signature>}"
DOMAIN="lscaturchio.xyz"
NPM_CERT_DIR="$HOME/homelab/npm/letsencrypt/live/${DOMAIN}"

export EPIK_SIGNATURE

echo "=== Issuing wildcard cert for *.${DOMAIN} ==="
~/.acme.sh/acme.sh \
  --issue \
  --dns dns_epik \
  -d "${DOMAIN}" \
  -d "*.${DOMAIN}" \
  --server letsencrypt

mkdir -p "${NPM_CERT_DIR}"

echo "=== Installing certs to NPM ==="
~/.acme.sh/acme.sh \
  --install-cert \
  -d "${DOMAIN}" \
  --cert-file   "${NPM_CERT_DIR}/cert.pem" \
  --key-file    "${NPM_CERT_DIR}/key.pem" \
  --fullchain-file "${NPM_CERT_DIR}/fullchain.pem" \
  --reloadcmd "docker exec npm nginx -s reload"

echo ""
echo "=== Done! ==="
echo "Now in NPM admin (http://172.16.0.20:81):"
echo "1. SSL Certificates → Add Certificate → Custom"
echo "2. Upload from: ${NPM_CERT_DIR}/"
echo "   - Certificate: fullchain.pem"
echo "   - Key: key.pem"
echo ""
echo "Cert auto-renews every 60 days via acme.sh cron."

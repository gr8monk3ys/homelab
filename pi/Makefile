# pi-lab operator interface. On the Pi: `make help`. From a laptop, the remote-*
# targets drive the Pi over `ssh $(PI_HOST)`.
REPO_DIR := $(shell dirname $(realpath $(firstword $(MAKEFILE_LIST))))
PI_HOST ?= pi
# The Stack: main compose file, plus Mastodon's when it is configured.
STACK := bash $(REPO_DIR)/scripts/ops/stack.sh
JOB = systemctl --user start --wait pi-lab-job@$(1).service

.DEFAULT_GOAL := help
.PHONY: help env bootstrap harden up down status logs update automation check \
	backup restore-drill tls \
	mastodon-up mastodon-quickstart mastodon-cloudflare-tunnel mastodon-status mastodon-backup mastodon-postgres-upgrade \
	remote-status remote-backup remote-restore-drill remote-state-capture remote-timers \
	remote-tunnel remote-zeroclaw-logs remote-zeroclaw-health

help: ## Show this help
	@awk 'BEGIN {FS = ":.*## "} /^[a-z-]+:.*## / {printf "  \033[1m%-28s\033[0m %s\n", $$1, $$2}' $(MAKEFILE_LIST)

# ── On the Pi ────────────────────────────────────────────────────────────────
env: ## Create .env from .env.example (never overwrites) and a backup passphrase
	@cd $(REPO_DIR) && test -f .env || { cp .env.example .env && chmod 600 .env && echo "created .env: fill in every change-me"; }
	@bash $(REPO_DIR)/scripts/backup/bootstrap_backup_passphrase.sh

bootstrap: env harden up automation ## Fresh Pi: env, host hardening, stack, automation
	@echo "bootstrap complete: see docs/playbooks/first-boot.md for the manual steps (TLS, NPM hosts)"

harden: ## SSH/UFW hardening and journald cap (idempotent; uses sudo)
	@bash $(REPO_DIR)/scripts/host/harden.sh

up: ## Start (or reconcile) the stack (includes Mastodon when configured)
	@$(STACK) up -d

down: ## Stop the stack
	@$(STACK) down

status: ## Containers, health and job timers
	@$(STACK) ps --format 'table {{.Name}}\t{{.Status}}'
	@systemctl --user list-timers --all --no-pager | grep -E 'NEXT|pi-lab-job|\.timer' || true

logs: ## Follow one service's logs: make logs S=nextcloud
	@$(STACK) logs -f --tail=100 $(S)

update: ## Deploy latest main safely (keeps runtime files git stops tracking)
	@bash $(REPO_DIR)/scripts/ops/update.sh

automation: ## Install/refresh the systemd --user job timers
	@bash $(REPO_DIR)/scripts/install_automation.sh

check: ## Run the validation suite (compose, shellcheck, promtool, systemd, bats)
	@bash $(REPO_DIR)/scripts/ci/check.sh

backup: ## Run every backup job now and wait for them
	@$(call JOB,pi-secrets-backup)
	@$(call JOB,appdata-backup)
	@$(call JOB,appdata-offsite-backup)
	@echo "backups ok (Mastodon: make mastodon-backup)"

restore-drill: ## Verify the latest offsite copies decrypt and validate: make restore-drill SET=appdata
	@bash $(REPO_DIR)/scripts/backup/restore_drill.sh $(or $(SET),secrets)

tls: ## Issue/renew the wildcard cert: make tls ACME_DNS_PROVIDER=dns_cf [NPM_CERT_ID=3]
	@$(if $(ACME_DNS_PROVIDER),ACME_DNS_PROVIDER=$(ACME_DNS_PROVIDER)) bash $(REPO_DIR)/scripts/ops/issue_tls_cert.sh $(NPM_CERT_ID)

# ── Mastodon ─────────────────────────────────────────────────────────────────
mastodon-quickstart: ## make mastodon-quickstart DOMAIN=social.example.com ADMIN_EMAIL=you@example.com
	@test -n "$(DOMAIN)" && test -n "$(ADMIN_EMAIL)" || { echo "usage: make $@ DOMAIN=... ADMIN_EMAIL=..."; exit 1; }
	@bash $(REPO_DIR)/scripts/apps/mastodon_quickstart.sh --domain "$(DOMAIN)" \
		--stream-domain "$(or $(STREAM_DOMAIN),stream.$(DOMAIN))" \
		--admin-email "$(ADMIN_EMAIL)" --admin-user "$(or $(ADMIN_USER),admin)"

mastodon-cloudflare-tunnel: ## Create/refresh the Cloudflare tunnel for Mastodon
	@bash $(REPO_DIR)/scripts/apps/mastodon_cloudflare_tunnel.sh \
		$(if $(DOMAIN),--domain "$(DOMAIN)",) \
		$(if $(STREAM_DOMAIN),--stream-domain "$(STREAM_DOMAIN)",) \
		$(if $(TUNNEL_NAME),--tunnel-name "$(TUNNEL_NAME)",)

mastodon-up: ## Start the main stack plus Mastodon (before MASTODON_LOCAL_DOMAIN is set)
	@$(STACK) --with-mastodon up -d

mastodon-status: ## Mastodon container status
	@$(STACK) --with-mastodon ps

mastodon-backup: ## Local + offsite Mastodon backup now
	@$(call JOB,mastodon-backup)
	@$(call JOB,mastodon-offsite-backup)

mastodon-postgres-upgrade: ## Move Mastodon's DB to a new Postgres major (dump/restore, auto-rollback): [TO=17.11-alpine]
	@bash $(REPO_DIR)/scripts/apps/mastodon_postgres_upgrade.sh $(if $(TO),--to $(TO))

# ── From a laptop (ssh $(PI_HOST)) ───────────────────────────────────────────
remote-status: ## Stack and timer status on the Pi
	@ssh $(PI_HOST) 'cd ~/homelab && make -s status'

remote-backup: ## Run the secrets backup on the Pi
	@ssh $(PI_HOST) '$(call JOB,pi-secrets-backup)'

remote-restore-drill: ## Run the secrets restore drill on the Pi
	@ssh $(PI_HOST) '$(call JOB,pi-restore-drill)'

remote-state-capture: ## Run the State capture job on the Pi now
	@ssh $(PI_HOST) '$(call JOB,pi-state-snapshot)'

remote-timers: ## List the Pi's job timers
	@ssh $(PI_HOST) 'systemctl --user list-timers --all --no-pager | grep -E "NEXT|\.timer"'

remote-tunnel: ## Tunnel to the Pi's zeroclaw gateway + ntfy
	@bash $(REPO_DIR)/scripts/ops/open_pi_gateway_tunnel.sh

remote-zeroclaw-logs: ## Tail zeroclaw logs on the Pi
	@bash $(REPO_DIR)/scripts/ops/pi_zeroclaw_logs.sh

remote-zeroclaw-health: ## Run the zeroclaw doctors on the Pi
	@ssh $(PI_HOST) 'export PATH="$$HOME/.cargo/bin:$$PATH"; zeroclaw doctor; zeroclaw channel doctor'

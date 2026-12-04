# CLAUDE.md

Self-hosted Kubernetes homelab on K3s. `setup-v2.sh` installs the
infrastructure layer plus the service catalogue: every directory under
`kubernetes/services/` has a `service.yaml` descriptor (group, opt-in,
ordered steps) and `scripts/lib/services.sh` is the one code path that
installs one. 65 services: 18 install under the default toggles, 38 are
opt-in by name, the rest wait on a group toggle. Runs live on one PC
(k3d: K3s in Docker Desktop) since 2026-09-27; never yet on bare metal — see
the README status line.

## How we work

`.claude/settings.json` loads four plugins from the `lorenzos-claude-code`
marketplace (gr8monk3ys/skills), in every clone and every cloud session. Use
them every time, not only when one happens to trigger:

- **Matt Pocock's skills** (`mattpocock-skills`) for the engineering process:
  `grilling` before building something new, `tdd` for any behaviour change,
  `diagnosing-bugs` for bugs, `code-review` before calling work done and `pr`
  for the PR body. Prefer them over overlapping skills from other plugins.
- **Ponytail** is always on: the simplest code that works, no unrequested
  abstractions or dependencies. Run `ponytail-review` on the diff before
  opening a PR and cut what the task didn't need.
- **Plan first:** anything bigger than a quick fix starts as a one-page plan
  in `docs/plans/` (skill `plan-first`), then a fresh context builds from it.
- **Prove it:** a failing test first, `./scripts/verify` green, and the change
  seen running, with desktop and phone screenshots for UI (skill `prove-it`).
  Set up what is missing yourself; stop only for a credential, API key or device.
- **Merging:** a green PR merges itself through the merge gate once
  `./scripts/verify` is green and the Claude review passed its head. Register
  the repo in orchestrator's `repos.yml` with `allow_reviewed: true`. Never arm
  GitHub's own auto-merge.
- **Secrets:** `.claude/settings.json` denies reading `.env` files and keys
  (examples and templates stay readable). Ask for a value; never work around
  the rule with a shell command.
- **Personal notes** go in `CLAUDE.local.md` (gitignored).
- **Tests:** `./scripts/verify` is the fast gate: `./scripts/ci.sh` with the
  pinned toolchain in `.tools/` (lint, kubeconform, services check and render,
  the shell test suites, helm lint, kustomize build), without the remote-chart
  helm smoke and the e2e default install. A hook runs it before a session can
  finish and won't let it end while it fails. Still run `just verify` before a
  PR, as "Checks" says. Never skip, weaken or delete a test to get it green.

## Run / test

```bash
./setup-v2.sh                    # idempotent installer; generates secrets first
./scripts/validate-setup.sh      # cluster health + hardcoded-password check
./scripts/install-dev-tools.sh   # pinned toolchain into .tools/ (no sudo)
./scripts/ci.sh                  # what CI runs: bash -n, shellcheck, yamllint, ruff, kubeconform, services check+render, render tests, toggle algebra, secrets drift + credential scan + credential-gate tests, DR phase-order check, helm lint, kustomize build, Renovate annotations in tools/versions.env
./scripts/services.sh list       # the catalogue; `check` validates descriptors, `render <dir>` renders without a cluster
./test/setup-kind.sh             # throwaway KinD cluster; test/validate.sh k8s
./test/e2e-default-install.sh    # the default install against a live etcd + kube-apiserver (CI runs it; no kubelet)
```

## Checks

Run `just verify` (`./scripts/ci.sh` then `./test/e2e-default-install.sh`, exactly the CI job) before opening a PR; `./scripts/install-dev-tools.sh` first, with `.tools/bin` on PATH. kubeconform writes JUnit to `reports/`; paste the lines from `python3 scripts/verify_summary.py kubeconform-manifests reports/kubeconform-manifests.xml` and `... kubeconform-services reports/kubeconform-services.xml` into the PR body under "Evidence" (counts are validated resources). CI writes the same `VERIFY stage=...` lines to its job summary.

## Where things live

- `kubernetes/{ingress,storage,backup,monitoring,dns,secrets,security}/` — infrastructure
- `kubernetes/services/<name>/` — one directory per app with a `service.yaml` descriptor (see `scripts/lib/services.sh` header); the descriptor's `group` maps to an `ENABLE_*`/`INSTALL_*` toggle and `optin: true` needs `OPTIN_SERVICES`. The directory also holds everything applied into the service's namespace: Pod Security labels in `namespace.yaml`, `resourcequota.yaml`, `pdb.yaml`, `networkpolicies.yaml` (`docs/adr/0009-a-service-namespace-carries-everything-applied-into-it.md`)
- `scripts/lib/{common,render,services}.sh` — shared preamble, the placeholder-rendering seam every applier uses, and `install_service`
- `kubernetes/security/` — CrowdSec, the policy templates, and Pod Security labels, quotas, PDBs and static NetworkPolicies for infrastructure namespaces only; `services check` fails if a file there names a service namespace, and each phase skips a namespace that does not exist
- `kubernetes/security/network-policies/` — static infrastructure policies applied by the installer; `templates/` holds the per-namespace policy templates a descriptor names in `networkPolicies:` (rendered by `scripts/lib/netpol.sh`)
- `kubernetes/secrets/sops/` — SOPS/age-encrypted Secrets for ArgoCD + KSOPS (opt-in GitOps)
- `kubernetes/gitops/argocd/apps/services/*.yaml` and `projects.yaml` — generated by `./scripts/services.sh argocd`; never edit by hand
- `helm/nextcloud/` — the one Helm chart; installed like any service through `kubernetes/services/nextcloud/service.yaml` (`kind: helm`)
- `scripts/lib/helm.sh` — chart repos and pinned Helm releases (`HELM_REPOS`, `HELM_INFRA_RELEASES`); every `helm upgrade --install` goes through `helm_release`
- `scripts/lib/secrets.sh` — the secret table; `generate-secrets.sh` and `sops-bootstrap.sh` are its two adapters
- `scripts/` — secrets, backup/restore, validation, DR; `tools/versions.env` pins every tool and chart version
- two tables carry "what is enabled": `SERVICE_GROUPS` in `scripts/lib/services.sh` (group → toggle, default, ArgoCD project, in install order) and `HELM_INFRA_RELEASES` in `scripts/lib/helm.sh` (release → chart, namespace, toggle, health check); ArgoCD's `ENABLE_GITOPS` default is the `argocd` row of `_health_infra_local_spec` in `scripts/lib/health.sh` (the other rows there, local-path, Garage and CrowdSec, have no toggle and always install). Add a row; never restate a default elsewhere
- `GLOSSARY.md` — the glossary (service, descriptor, group, opt-in, placeholder, render); `docs/adr/` — decisions; `docs/research/` — research notes
- `docs/credentials.md` documents how to read every generated secret (`generate-secrets.sh --list` is the authoritative list, not the doc); `docs/runbooks/` are day-2 docs
- `pi/` — the Raspberry Pi 5 Docker Compose stack (was the pi-lab repo, merged with its history); its own `pi/CLAUDE.md` and `make check`, run in CI as the `pi` job
- `archive/legacy` branch — the removed `legacy/` and `extras/` trees

## Rules

- Never commit a credential, not even as an example. Apps read `ExternalSecret`s; a new secret is one `secret` row in `scripts/lib/secrets.sh`.
- A new service is `kubernetes/services/<name>/` plus its `service.yaml`; CI fails on a directory without one. Never add a per-service block to `setup-v2.sh`.
- Every script sources `scripts/lib/common.sh`; anything that applies repo manifests goes through `scripts/lib/render.sh` (never raw `kubectl apply -f` on a repo path).
- Containers: `allowPrivilegeEscalation: false`, `capabilities.drop: [ALL]`, `runAsNonRoot` where the image allows.
- Databases are a separate workload per app, never a sidecar: a Deployment with its own PVC, not a StatefulSet (nothing here needs the stable network identity or ordinal scaling a StatefulSet buys; `kind: StatefulSet` appears nowhere under `kubernetes/services/`).
- Any single-replica Deployment that mounts a ReadWriteOnce volume, database or not, uses `strategy: Recreate`. ReadWriteOnce restricts a volume to one node, not one pod, so a rolling update either briefly runs two writers on the same node or stalls when the new pod is scheduled to another node. `./scripts/services.sh check` enforces it. Two Deployments sharing one ReadWriteOnce claim need required `podAffinity` to land on the same node (wireguard-ui, calibre-web).
- `config/homelab.yaml` holds only the eight keys `homelab_load_config` reads (domain, timezone, email, environment, cluster issuer, GitOps repo URL, Ollama URL, Immich ML URL); env vars override it. `ENVIRONMENT` is parsed but unused. Versions live in `tools/versions.env`, and what installs is chosen by the `ENABLE_*`/`INSTALL_*`/`OPTIN_SERVICES` toggles.
- No kustomize overlay: the descriptor catalogue is the desired state (`docs/adr/0003-no-kustomize-overlay.md`). The only kustomizations are the ArgoCD app-of-apps and the SOPS store.
- `ansible/` is host prep for K3s nodes (`just ansible-prep`, before `setup-v2.sh`); see `ansible/README.md`.
- Repo is private: Actions minutes are capped. Keep CI to the one `ci.yml`; nothing scheduled.

## Agent skills

### Issue tracker

GitHub Issues on `gr8monk3ys/homelab`, via the `gh` CLI. See `docs/agents/issue-tracker.md`.

### Triage labels

The five canonical roles, label string equal to role name. See `docs/agents/triage-labels.md`.

### Domain docs

Single-context: `GLOSSARY.md` + `docs/adr/` at the repo root. See `docs/agents/domain.md`.

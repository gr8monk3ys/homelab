---
name: verify
description: Validates the homelab service catalogue and renders one service's manifests with no cluster, using the pinned tools in .tools/; points at the live-API-server install test.
---

# Verify homelab

There is no app to boot: the runnable thing is the installer's own code path (`scripts/lib/services.sh`), which renders without a cluster.

## Install

Pinned toolchain into `.tools/` (no sudo), then put it on PATH:

```bash
./scripts/install-dev-tools.sh
export PATH="$PWD/.tools/bin:$PWD/.tools/venv/bin:$PATH"
```

## Check the catalogue and render a service

```bash
./scripts/services.sh check
out=$(mktemp -d)
./scripts/services.sh render "$out" homepage
grep -rh '^kind:' "$out" | sort | uniq -c
rm -rf "$out"
```

Expected: `services_check: 65 services OK` (the count follows `kubernetes/services/`), then `✅ Service homepage installed` and one each of ClusterRole, ClusterRoleBinding, ConfigMap, Deployment, Ingress, Namespace, ResourceQuota, Service, ServiceAccount. Nothing is applied anywhere.

## The default install against a live API server

```bash
./test/e2e-default-install.sh
```

Starts etcd and kube-apiserver from `.tools/e2e/` on ports 23790 and 26443, runs `./setup-v2.sh` with the defaults, asserts on what landed, and stops both on exit. Expected last line: `e2e: default install verified against a live API server`. About 2 minutes; needs network the first time.

Never run `./setup-v2.sh` or `services.sh install` by hand to verify: they write to whatever cluster the current kubeconfig points at.

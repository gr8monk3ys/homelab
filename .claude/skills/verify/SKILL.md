---
name: verify
description: Validates the Flux tree offline (yamllint, kustomize build per Flux Kustomization, kubeconform, the policy rules) with no cluster.
---

# Verify homelab

There is no app to boot without a cluster: the runnable check is rendering every Flux Kustomization the way Flux would and validating the result.

## Install

`hack/validate.sh` needs `yamllint`, `kustomize`, `kubeconform`, `flux` (for `envsubst`) and `yq` on PATH. On this PC they come from mise; CI downloads pinned versions in `.github/workflows/ci.yml`.

## Run

```bash
./hack/validate.sh
```

Expected: a `== <name>` section per Flux Kustomization, each `Invalid: 0, Errors: 0`, and a last line of `ok`. Nothing is applied anywhere.

Never run `./hack/bootstrap.sh` or `flux reconcile` to verify: they write to whatever cluster the current kubeconfig points at.

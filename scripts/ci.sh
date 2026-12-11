#!/bin/bash
set -euo pipefail

# Local/CI quality gate for the repo.
#
# In CI, GitHub sets CI=true. In that case, missing tools are treated as errors.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

source "$SCRIPT_DIR/lib/common.sh"

# have <cmd>: the dependency check, through require_cmd (scripts/lib/common.sh).
# In CI a missing tool is an error (require_cmd exits); outside CI it only
# skips the checks that need it: REQUIRE_CMD_SOFT, set for this one call,
# turns the exit into a warning and rc 1, and the caller returns.
have() {
  if [[ "${CI:-}" == "true" ]]; then
    require_cmd "$1"
  else
    REQUIRE_CMD_SOFT=true require_cmd "$1" "skipping related checks"
  fi
}

run_bash_syntax() {
  log "Bash syntax check (bash -n)..."
  local files=()
  while IFS= read -r f; do
    files+=("$f")
  done < <(find "$REPO_ROOT" -type f -name "*.sh" -print | sort)

  # Include top-level scripts without a .sh suffix.
  for f in "$REPO_ROOT/setup-v2.sh" "$REPO_ROOT/setup.sh" "$REPO_ROOT/setup.sh.deprecated"; do
    [[ -f "$f" ]] && files+=("$f")
  done

  local f
  for f in "${files[@]}"; do
    bash -n "$f"
  done
}

run_shellcheck() {
  if ! have shellcheck; then
    return 0
  fi

  log "ShellCheck..."
  local files=()
  [[ -f "$REPO_ROOT/setup-v2.sh" ]] && files+=("$REPO_ROOT/setup-v2.sh")

  while IFS= read -r f; do
    files+=("$f")
  done < <(find "$REPO_ROOT/scripts" -type f -name "*.sh" -print | sort)

  while IFS= read -r f; do
    files+=("$f")
  done < <(find "$REPO_ROOT/test" -type f -name "*.sh" -print | sort)

  # ShellCheck: follow sourced files (-x) and ignore info/style findings in CI.
  shellcheck -x -s bash -S warning "${files[@]}"
}

run_yamllint() {
  if ! have yamllint; then
    return 0
  fi

  log "yamllint..."
  [[ -f "$REPO_ROOT/.yamllint.yaml" ]] || error "Missing .yamllint.yaml"

  yamllint -c "$REPO_ROOT/.yamllint.yaml" \
    "$REPO_ROOT/.github" \
    "$REPO_ROOT/ansible" \
    "$REPO_ROOT/config" \
    "$REPO_ROOT/kubernetes" \
    "$REPO_ROOT/helm"
}

# kubeconform_junit <stage> <file>...: validate, writing one JUnit testcase per
# resource to reports/<stage>.xml, which scripts/verify_summary.py turns into
# the VERIFY evidence line. The report is printed when validation fails.
kubeconform_junit() {
  local stage="$1"
  shift
  local report="$REPO_ROOT/reports/$stage.xml"
  mkdir -p "$REPO_ROOT/reports"
  if ! kubeconform \
    -strict \
    -ignore-missing-schemas \
    -schema-location default \
    -schema-location 'https://raw.githubusercontent.com/datreeio/CRDs-catalog/main/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json' \
    -output junit \
    "$@" > "$report"; then
    cat "$report"
    error "kubeconform found invalid resources ($stage)"
  fi
  log "kubeconform ($stage): $(grep -o '<testcase' "$report" | wc -l) resources checked, report in reports/$stage.xml"
}

run_ruff() {
  if ! have ruff; then
    return 0
  fi

  log "ruff..."
  ruff check "$REPO_ROOT"
}

run_kubeconform() {
  if ! have kubeconform; then
    return 0
  fi

  log "kubeconform (Kubernetes manifests)..."
  local files=()
  while IFS= read -r f; do
    files+=("$f")
  done < <(
    find "$REPO_ROOT/kubernetes" -type f \( -name "*.yaml" -o -name "*.yml" \) \
      ! -name "values.yaml" \
      ! -name "*.values.yaml" \
      ! -name "*.sops.yaml" \
      ! -name "*.sops.yml" \
      ! -name "*-patch.yaml" \
      ! -name "*-patch.yml" \
      ! -name "kustomization.yaml" \
      ! -name "kustomization.yml" \
      ! -name "service.yaml" \
      -print | sort
  )

  if [[ ${#files[@]} -eq 0 ]]; then
    warning "No Kubernetes YAML manifests found under kubernetes/ (unexpected)"
    return 0
  fi

  kubeconform_junit kubeconform-manifests "${files[@]}"
}

run_services_check() {
  # The service catalogue is the installer's interface, so CI tests through it:
  # every kubernetes/services/<name>/ has a valid service.yaml, and every service
  # renders (with non-default placeholders) into manifests kubeconform accepts.
  if ! have yq; then
    return 0
  fi

  log "services check (descriptors)..."
  "$REPO_ROOT/scripts/services.sh" check

  log "argocd check (generated app-of-apps is current)..."
  "$REPO_ROOT/scripts/services.sh" argocd --check

  log "secrets check (producer vs ExternalSecret consumers, credentials in manifests)..."
  "$REPO_ROOT/scripts/secrets-check.sh"

  # What actually installs under the toggles; the render below deliberately
  # ignores them, so this is the only gate on the toggle algebra.
  log "toggle algebra (service_enabled under the ENABLE_*/OPTIN_SERVICES toggles)..."
  "$REPO_ROOT/test/toggles.sh"

  log "render rules (render_stream placeholders, metacharacters, rule order)..."
  "$REPO_ROOT/test/render.sh"

  log "credential scan coverage (fixtures generated at run time)..."
  "$REPO_ROOT/test/credentials.sh"

  log "disaster recovery phase order (against setup-v2.sh main())..."
  "$REPO_ROOT/test/dr-phases.sh"

  if ! have kubeconform; then
    return 0
  fi

  log "services render + kubeconform (through install_service)..."
  local render_dir
  render_dir="$(mktemp -d "${TMPDIR:-/tmp}/homelab-render.XXXXXX")"
  # shellcheck disable=SC2064  # expand now: the path is fixed
  trap "rm -rf '$render_dir'" RETURN
  DOMAIN="ci.example.test" \
    ADMIN_EMAIL="ci@example.test" \
    TIMEZONE="Europe/Amsterdam" \
    CERT_MANAGER_CLUSTER_ISSUER="letsencrypt-staging" \
    "$REPO_ROOT/scripts/services.sh" render "$render_dir" >/dev/null

  # Infrastructure manifests go through the same seam (placeholders included).
  log "infrastructure render (through render_stream)..."
  local f rel
  while IFS= read -r f; do
    rel="${f#"$REPO_ROOT"/}"
    mkdir -p "$render_dir/$(dirname "$rel")"
    DOMAIN="ci.example.test" ADMIN_EMAIL="ci@example.test" TIMEZONE="Europe/Amsterdam" \
      CERT_MANAGER_CLUSTER_ISSUER="letsencrypt-staging" \
      "$REPO_ROOT/scripts/services.sh" render-file "$f" > "$render_dir/$rel"
  done < <(
    find "$REPO_ROOT/kubernetes" -type f \( -name "*.yaml" -o -name "*.yml" \) \
      ! -path "$REPO_ROOT/kubernetes/services/*" \
      ! -path "$REPO_ROOT/kubernetes/secrets/sops/*" \
      ! -name "values.yaml" ! -name "*.values.yaml" ! -name "*-patch.yaml" \
      ! -name "kustomization.yaml" -print | sort
  )

  if grep -rl "homelab\.local" "$render_dir" >/dev/null; then
    grep -rl 'homelab\.local' "$render_dir" | sed "s|^$render_dir/|  |"
    error "Rendered manifests above still contain the homelab.local placeholder"
  fi

  local files=()
  while IFS= read -r f; do
    files+=("$f")
  done < <(find "$render_dir" -type f -name "*.yaml" -print | sort)

  kubeconform_junit kubeconform-services "${files[@]}"
}

run_helm_lint() {
  if ! have helm; then
    return 0
  fi

  log "helm lint..."
  local chart
  local found=false
  for chart in "$REPO_ROOT"/helm/*; do
    if [[ -f "$chart/Chart.yaml" ]]; then
      found=true
      # Avoid polluting the working tree with downloaded subcharts.
      local tmp_chart
      tmp_chart="$(mktemp -d "${TMPDIR:-/tmp}/homelab-chart.XXXXXX")"
      cp -a "$chart/." "$tmp_chart/"

      if ! (cd "$tmp_chart" && helm dependency build >/dev/null); then
        if [[ "${CI:-}" == "true" ]]; then
          error "helm dependency build failed for $chart"
        fi
        warning "helm dependency build failed for $chart (continuing with lint)"
      fi

      helm lint "$tmp_chart"
      rm -rf "$tmp_chart"
    fi
  done
  if [[ "$found" != "true" ]]; then
    warning "No Helm charts found under helm/*"
  fi
}

run_helm_remote_smoke() {
  if ! have helm; then
    return 0
  fi

  # Every third-party chart the installer pins (HELM_INFRA_RELEASES in
  # scripts/lib/helm.sh) is templated in render mode, through the same
  # helm_release the installer uses, so CI never keeps its own chart list.
  if [[ "${CI:-}" != "true" && "${HELM_REMOTE_SMOKE:-false}" != "true" ]]; then
    log "helm template smoke (remote charts) skipped (set HELM_REMOTE_SMOKE=true to run locally)"
    return 0
  fi

  log "helm template smoke (remote charts, through helm_release)..."
  source "$SCRIPT_DIR/lib/render.sh"
  source "$SCRIPT_DIR/lib/helm.sh"

  local render_dir
  render_dir="$(mktemp -d "${TMPDIR:-/tmp}/homelab-helm-smoke.XXXXXX")"
  # shellcheck disable=SC2064  # expand now: the path is fixed
  trap "rm -rf '$render_dir'" RETURN
  homelab_load_config >/dev/null

  # helm_template_all warns and skips a chart it cannot fetch; here that is a failure in CI.
  HOMELAB_APPLY_MODE=render HOMELAB_RENDER_DIR="$render_dir" run_isolated helm_template_all
  if [[ "$RUN_ISOLATED_STATUS" -ne 0 ]]; then
    if [[ "${CI:-}" == "true" ]]; then
      error "helm template failed for one or more charts (see warnings above)"
    fi
    warning "helm template skipped one or more charts (chart repos unreachable?)"
  fi
}

run_kustomize_build() {
  if ! have kustomize; then
    return 0
  fi

  # The only kustomizations in the repo are the ArgoCD app-of-apps and the
  # SOPS secret store (docs/adr/0003-no-kustomize-overlay.md). The SOPS one
  # needs the KSOPS exec plugin and an age key, so it is not built here.
  local dir
  for dir in \
    "$REPO_ROOT/kubernetes/gitops/argocd/apps/core" \
    "$REPO_ROOT/kubernetes/gitops/argocd/apps/full"; do
    if [[ -f "$dir/kustomization.yaml" ]]; then
      log "kustomize build (${dir#"$REPO_ROOT"/})..."
      kustomize build --load-restrictor LoadRestrictionsNone "$dir" >/dev/null
    fi
  done
}

run_docs_check() {
  log "Docs check..."
  local required=("README.md" "CLAUDE.md" "AGENTS.md")
  local missing=()
  local f
  for f in "${required[@]}"; do
    if [[ ! -f "$REPO_ROOT/$f" ]]; then
      missing+=("$f")
    fi
  done
  if [[ ${#missing[@]} -ne 0 ]]; then
    error "Missing required docs: ${missing[*]}"
  fi
}

# Every pin in tools/versions.env carries a `# renovate:` comment (except the
# ones that move with another pin), and every chart repo named there is a row
# of HELM_REPOS in scripts/lib/helm.sh. A new pin without one is never updated.
run_renovate_annotations_check() {
  log "Renovate annotations check..."
  local unannotated=("KUBECTL_VERSION" "KIND_NODE_IMAGE" "ENVTEST_VERSION" "PROMETHEUS_OPERATOR_VERSION")
  local prev="" line name url bad=()
  while IFS= read -r line; do
    line="${line%$'\r'}"
    if [[ "$line" =~ ^([A-Z0-9_]+)= ]]; then
      name="${BASH_REMATCH[1]}"
      if [[ "$prev" != "# renovate: "* && " ${unannotated[*]} " != *" $name "* ]]; then
        bad+=("$name has no # renovate: comment")
      fi
    fi
    prev="$line"
  done < "$REPO_ROOT/tools/versions.env"
  while IFS= read -r url; do
    grep -qF "=${url}\"" "$REPO_ROOT/scripts/lib/helm.sh" || bad+=("registryUrl $url is not in HELM_REPOS")
  done < <(grep -oE 'registryUrl=[^ ]+' "$REPO_ROOT/tools/versions.env" | cut -d= -f2- | tr -d '\r')
  if [[ ${#bad[@]} -ne 0 ]]; then
    error "tools/versions.env: ${bad[*]}"
  fi
}

main() {
  cd "$REPO_ROOT"

  run_bash_syntax
  run_shellcheck
  run_yamllint
  run_ruff
  run_kubeconform
  run_services_check
  run_helm_lint
  run_helm_remote_smoke
  run_kustomize_build
  run_docs_check
  run_renovate_annotations_check

  log "All checks passed."
}

main "$@"

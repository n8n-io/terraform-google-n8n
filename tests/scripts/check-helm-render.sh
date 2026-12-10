#!/usr/bin/env bash
# Render the Helm values the module sends to helm_release.n8n against the chart
# version that release pins. Requires Terraform, Helm, jq and network access to
# the chart registry. No Google Cloud or cluster credentials.
#
# Why this exists: helm_release.values is unknown under plan mocks (see
# AGENTS.md's "Known mock provider limitations"), so the plan-time suites
# cannot see the values the module hands to Helm, and a retired or misplaced
# chart-2.0 key would otherwise surface only on a live deploy. Chart 2.0's
# values schema is strict, so any such key fails the apply.
#
# Each target below has a tests/helm-render.tftest.hcl that pins the computed
# values the values map reads (override_resource, override_during = plan),
# which makes helm_release.n8n's planned `values` known. This script runs that
# file with `terraform test -verbose -json` and, for every run that plans the
# release, lifts the planned values, repository and version out of the plan
# and runs `helm template` on them. The chart version is read from the
# release, not from the module default, so a run that sets its own
# n8n_chart_version is rendered against that chart.
#
# Targets:
#   .               the module itself, one run per group of inputs that
#                   changes the values' shape. This is where coverage lives.
#   examples/small  a real caller's wiring, at module defaults.
#   examples/medium a real caller's wiring, with the sizing-tier overrides.
# The other examples are deliberately not targets: they add no value shapes
# the root runs don't already render.
#
# It proves the values render. It does not prove the rendered objects are
# accepted by a cluster, and it checks nothing about the Google Cloud side. It
# also cannot catch a typo the chart's schema doesn't check: env var names
# under env.* (only their format is checked), or the contents of
# extraVolumes, dnsConfig, podAnnotations and the KEDA trigger metadata.
# Plan-time asserts cover only the parts built in the module's own locals
# (caller extra volumes, the DNS config, the extra env maps). Keys written
# inline in local.n8n_helm_values, such as the default worker's KEDA trigger
# metadata keys, have no plan-time assert: a typo there shows up only on a
# live deploy.
#
# Usage: check-helm-render.sh [target ...]   (default: every target above)
# N8N_CHART_DIR: render against a local chart checkout instead of pulling the
# release's version, for a chart still in review. Resolved before this script
# cd's to the repo root. Every run is rendered against that one chart.
set -euo pipefail
if [[ -n "${N8N_CHART_DIR:-}" ]]; then
  chart_dir_arg=$N8N_CHART_DIR
  N8N_CHART_DIR="$(cd "$chart_dir_arg" && pwd)" || {
    echo "N8N_CHART_DIR not found: $chart_dir_arg" >&2
    exit 1
  }
fi
cd "$(dirname "${BASH_SOURCE[0]}")/../.."
for tool in terraform helm jq; do
  command -v "$tool" >/dev/null || {
    echo "Required tool missing: $tool" >&2
    exit 1
  }
done

ALL_TARGETS=(. examples/small examples/medium)
targets=("$@")
((${#targets[@]})) || targets=("${ALL_TARGETS[@]}")

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
failed=()

# render <label> <file holding one helm_release change as JSON>
render() {
  local label=$1 change=$2 repository version namespace chart chart_dir objects
  if ! jq -e '(.after_unknown.values // true) | type == "array" and all(. == false)' "$change" >/dev/null; then
    echo "FAIL: $label: helm_release.n8n values are still unknown at plan; a value the values map reads needs an override in that tests/helm-render.tftest.hcl" >&2
    failed+=("$label")
    return
  fi
  # The module sends exactly one values document. A second one would be merged
  # over the first by Helm, so require one known string rather than render
  # only element 0 and miss whatever a later document overrides.
  if ! jq -e '(.after.values | type == "array" and length == 1) and (.after.values[0] | type == "string")' "$change" >/dev/null; then
    echo "FAIL: $label: expected helm_release.n8n to plan exactly one values document; render the whole list here if the module now sends more" >&2
    failed+=("$label")
    return
  fi
  jq -r '.after.values[0]' "$change" >"$change.values.yaml"
  repository=$(jq -r '.after.repository' "$change")
  version=$(jq -r '.after.version' "$change")
  namespace=$(jq -r '.after.namespace // "n8n"' "$change")

  if [[ -n "${N8N_CHART_DIR:-}" ]]; then
    chart="$N8N_CHART_DIR"
    version="local"
  else
    chart_dir="$tmp/chart-$(printf '%s' "$repository@$version" | tr -c 'A-Za-z0-9.-' _)"
    if [[ ! -d "$chart_dir" ]]; then
      # OCI registries take the chart reference directly; a classic HTTP
      # repository needs --repo.
      local ref=("$repository/n8n")
      [[ "$repository" == oci://* ]] || ref=(n8n --repo "$repository")
      if ! helm pull "${ref[@]}" --version "$version" --untar --untardir "$chart_dir" >/dev/null 2>"$change.pull.err"; then
        rm -rf "$chart_dir"
        echo "FAIL: $label: could not pull chart $version from $repository:" >&2
        sed 's/^/  /' "$change.pull.err" >&2
        failed+=("$label")
        return
      fi
    fi
    chart="$chart_dir/n8n"
  fi

  if helm template n8n "$chart" --namespace "$namespace" -f "$change.values.yaml" >"$change.rendered.yaml" 2>"$change.helm.err"; then
    objects=$(grep -c '^kind:' "$change.rendered.yaml" || true)
    echo "PASS: $label renders against chart $version ($objects objects)"
  else
    echo "FAIL: $label: helm template rejected the values against chart $version:" >&2
    sed 's/^/  /' "$change.helm.err" >&2
    failed+=("$label")
  fi
}

for target in "${targets[@]}"; do
  name=${target#examples/}
  [[ "$target" == . ]] && name=module
  # The target name is only a label: a target such as examples/.. would
  # otherwise put the plan JSON outside $tmp and out of the trap's reach.
  work=$(mktemp -d "$tmp/target.XXXXXX")
  if [[ ! -f "$target/tests/helm-render.tftest.hcl" ]]; then
    echo "FAIL: $name: no $target/tests/helm-render.tftest.hcl" >&2
    failed+=("$name")
    continue
  fi
  log="$work/test.json"
  if ! (cd "$target" && terraform init -backend=false -input=false >/dev/null &&
    terraform test -filter=tests/helm-render.tftest.hcl -verbose -json) >"$log" 2>"$work/test.err"; then
    echo "FAIL: $name: terraform test failed" >&2
    # A run fails on an error, or on any `check` block whose assertion fails
    # (terraform test promotes those warnings to failures).
    jq -r 'select(.type == "diagnostic" and (.diagnostic.severity == "error" or (.diagnostic.summary | test("^Check block"))))
           | "  " + (.["@testrun"] // "-") + ": " + .diagnostic.summary + ": " + ((.diagnostic.detail // "") | .[0:400])' "$log" 2>/dev/null | head -20 >&2 || true
    cat "$work/test.err" >&2
    failed+=("$name")
    continue
  fi

  # Every run in the file (taken from its completion event, so a run that
  # emits no plan, such as a `command = apply` run, still counts) must produce
  # exactly one plan holding exactly one helm_release.n8n, wherever the target
  # nests the module. Otherwise a run could drop out of the render without
  # failing anything. Output: "<run> <plans> <releases>" per run.
  jq -rs '([.[] | select(.type == "test_run" and .test_run.progress == "complete") | .test_run.run] | unique) as $runs
          | . as $events | $runs[] as $run
          | [$events[] | select(.type == "test_plan" and .["@testrun"] == $run)] as $plans
          | "\($run) \($plans | length) \([$plans[].test_plan.resource_changes[]? | select(.type == "helm_release" and .name == "n8n")] | length)"' "$log" >"$work/counts"
  if [[ ! -s "$work/counts" ]]; then
    echo "FAIL: $name: no run completed" >&2
    failed+=("$name")
    continue
  fi
  bad=$(awk '$2 != 1 || $3 != 1 { printf "%s%s (%s plans, %s releases)", sep, $1, $2, $3; sep = ", " }' "$work/counts")
  if [[ -n "$bad" ]]; then
    echo "FAIL: $name: each run must produce one plan with one helm_release.n8n: $bad" >&2
    failed+=("$name")
    continue
  fi
  # Run names are HCL identifiers, so they are safe in file names. The "run."
  # prefix keeps a run named e.g. "test" from overwriting test.json above.
  while read -r run _; do
    jq -c --arg run "$run" 'select(.type == "test_plan" and .["@testrun"] == $run)
         | .test_plan.resource_changes[]
         | select(.type == "helm_release" and .name == "n8n") | .change' "$log" >"$work/run.$run.json"
    render "$name/$run" "$work/run.$run.json"
  done <"$work/counts"
done

if ((${#failed[@]})); then
  echo "FAILED: ${failed[*]}" >&2
  exit 1
fi

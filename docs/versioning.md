# Versioning inventory

Every version this module pins, where it lives, and which tier a bump falls
into. See [`README.md`, Compatibility](../README.md#compatibility) for the
headline provider floors and [`docs/upgrading-n8n.md`](./upgrading-n8n.md) for
upgrade guidance when a bump changes behavior.

## Bump tiers

- **Patch-safe**: bumping the pin alone, with no other change, is expected to
  be a no-op or a strict improvement (bug fixes, security patches). Safe to
  bump on its own PR with a green `terraform test`/`tflint`/`checkov` run.
- **Minor-required**: the pin change alone can shift rendered behavior (a new
  chart default, a new provider resource shape) even though the module's own
  interface does not change. Needs a `CHANGELOG.md` entry explaining what
  moved, even if no module input/output changed.
- **Verification-required**: the pin crosses a boundary that needs a live
  check before merging (a provider major version, a Kubernetes/GKE version
  floor, a database engine major). Needs the live verification recorded in
  `CHANGELOG.md` or a `verification-report.md`, not just a green plan-time
  test.

## Terraform providers (`versions.tf`)

| Provider | Current constraint | Tier to bump |
| --- | --- | --- |
| `hashicorp/google` | `~> 8.9` | Verification-required (major); patch-safe within `8.x`. Moved from `~> 6.23` after the 7.0 and 8.0 upgrade guides were checked against the module's resources and `docs/build-time-decisions.md`'s provider claims were re-verified against `v8.7.0`; raised again from `~> 8.0` to `~> 8.9` so `gke.tf` can create the GKE cluster without a default node pool instead of the deprecated `remove_default_node_pool` (n8n-io/terraform-google-n8n#55; that behavior was checked against `v8.11.0`). The features that set the old floor (`google_sql_user.password_wo`/`password_wo_version` from 6.23.0, `google_container_cluster.secret_manager_config` from 6.1) exist in 8.x too |
| `hashicorp/google-beta` | `~> 8.9` | Same as `google`; kept in lockstep |
| `hashicorp/kubernetes` | `~> 3.0` | Verification-required (major); patch-safe within `3.x` |
| `hashicorp/helm` | `~> 3.0` | Verification-required (major); patch-safe within `3.x` |
| `gavinbunney/kubectl` | `~> 1.14` | Minor-required: this provider applies the raw Ingress-support CRs (`BackendConfig`/`FrontendConfig`/`ManagedCertificate`); verify `kubectl_manifest` behavior is unchanged before bumping |
| `hashicorp/tls` | `~> 4.0` | Patch-safe within `4.x`; verification-required across a major |
| `hashicorp/random` | `~> 3.0` | Patch-safe within `3.x` |
| `hashicorp/time` | `~> 0.14` | Patch-safe: additive-only upstream, see its own CHANGELOG before assuming a 0.x bump is safe |

`modules/controllers/versions.tf` pins `kubernetes`/`helm` independently and
must move in lockstep with the root pins above; `terraform test` in both
locations catches drift, but nothing enforces the two files stay textually
identical.

## Application and controller charts (`variables.tf`)

| Chart | Default (`variables.tf`) | Tier to bump |
| --- | --- | --- |
| n8n (`n8n_chart_version`, `oci://ghcr.io/n8n-io/n8n-helm-chart`) | `2.0.0` | Minor-required within a major: run `tests/scripts/chart-values-diff.sh <candidate>`, **and diff `charts/n8n/templates/` between the two tags** (the 1.11.0 to 1.13.0 values diff showed only the pause keys and the `image.tag` default, while the template diff carried the two changes that actually mattered: worker `replicas` ownership and the main task-runner sidecar; 1.13.0 to 1.14.0 renamed the chart-rendered `WEBHOOK_URL` to `N8N_WEBHOOK_URL` without a release-note entry; 1.14.0 to 1.15.0 renamed the chart-rendered `DB_POSTGRESDB_SSL` to `DB_POSTGRESDB_SSL_ENABLED`, duplicating the module's own entry, which only `check-n8n-chart.sh` caught; 1.15.0 to 1.16.0 added a chart-level guard rejecting `replicaCount`/`hpa.main.maxReplicas` above 1 without `multiMain.enabled`, which this module's existing value derivation already satisfied, and stopped rendering the main PDB at one replica), then re-run `tests/scripts/check-n8n-chart.sh` against the new default. **Verification-required across a major**: 1.16.0 to 2.0.0 (n8n-io/n8n-hosting#250) replaced every `extraEnv`/`extraEnvFrom` list with per-component `env`/`chartEnvOverrides`/`envFrom` maps, retired `secretRefs.env.N8N_HOST`/`N8N_PORT`/`N8N_PROTOCOL` and `webhook.timeout`, and made `queueMode.workerConcurrency` + `executions.concurrency.productionLimit` mutually exclusive in queue mode; read `UPGRADING.md` in the chart repo before picking up the next major. **This PR's own 1.16.0-to-2.0.0 bump has not yet recorded that live check**: `check-n8n-chart.sh`/`terraform test` prove the rendered values against the real `v2.0.0` tag, but nothing here has been applied to a live cluster (see the PR description and `docs/manual-verification-checklist.md`); do not treat this row as satisfied until that live verification lands |
| KEDA (`keda_chart_version`, `https://kedacore.github.io/charts`) | `2.21.0` | Minor-required: KEDA's own compatibility matrix pins a Kubernetes-version window independent of this module's (KEDA 2.21 is tested on Kubernetes v1.34 to v1.36, 2.20 on v1.33 to v1.35; <https://keda.sh/docs/2.21/operate/cluster/>). Read the release's "Before upgrading" notes for breaking changes to scalers and authentication, then check them against `keda.tf`, which uses only `secretTargetRef`. Verify with a live in-place upgrade of `examples/small` from the previous default and the smoke test with `LOAD_TEST=true` (worker scaling), and record the result in `CHANGELOG.md`; KEDA's tested window is not enforced and does not move this module's own Kubernetes floor, so the row stays Minor-required |

## Database (`variables_gcp.tf`)

| Setting | Default | Tier to bump |
| --- | --- | --- |
| `postgres_version` | `POSTGRES_18` | Verification-required (major): raising it on an existing instance runs Cloud SQL's in-place major version upgrade, with downtime; Cloud SQL has no in-place downgrade. Changing the default changes existing deployments that do not set it, so treat it as a breaking change. See [`docs/upgrading-n8n.md`](./upgrading-n8n.md#moving-to-the-postgresql-18-default). |

## GKE version (`variables_gcp.tf`)

Unlike AWS's fixed `kubernetes_version` input, this module tracks GKE's own
release channel rather than pinning a Kubernetes minor directly:

| Setting | Default | Tier to bump |
| --- | --- | --- |
| `gke_release_channel` | `STABLE` | Verification-required: switching channel changes which Kubernetes minors GKE auto-upgrades the cluster through. `EXTENDED` gives a minor about 10 more months of security patches past standard support, and adds a per-cluster fee while the cluster's minor is in that extended support period. GKE starts moving clusters to the next minor about 2 months before extended support ends, unless a maintenance exclusion holds the minor until the end date. |
| `gke_min_master_version` | `""` (channel decides) | Verification-required if set to a specific minor: confirm the channel still offers it. `null`, `"latest"`, and `"-"` are also accepted. |
| `gke_maintenance_recurring_window` / `gke_maintenance_exclusions` | `null` / `[]` (no restriction) | Not a version pin. The recurring window confines non-emergency maintenance to a set time. Exclusions, which require the window, hold upgrades back for a limited period: `NO_MINOR_UPGRADES` holds the minor until at most its end of support, and `NO_UPGRADES` lasts at most 90 days. Once the minor's support ends, GKE forces the upgrade, and a `NO_UPGRADES` exclusion can defer that by at most 90 days. See `docs/troubleshooting.md` for delaying an upgrade past a business-critical period. |

Since n8n-io/terraform-google-n8n#55, `google_container_cluster.n8n` (`gke.tf`)
can create the cluster without a default node pool, which needs a
control-plane version of `1.36.4-gke.1469000` or later. `gke.tf`'s
`local.gke_no_default_pool` decides:

- `gke_min_master_version` empty, `null`, or `"-"`: the channel default
  decides. `REGULAR`, `RAPID`, and `EXTENDED` take the new shape. `STABLE`,
  the module default, takes the legacy shape, because its default version
  was below the floor when checked on 2026-12-08.
- `gke_min_master_version` provably at or above the floor (a `1.37` or
  later prefix, a `1.36.5` or later prefix, or `1.36.4-gke.<build>` with a
  build of at least `1469000`): the new shape, on any channel.
- Any other value, including a lower version, a bare `1.36` or `1.36.4`
  prefix, or `"latest"`: the legacy shape (`remove_default_node_pool =
  true`, `initial_node_count = 1`, a cluster-level `node_config`). It works
  on every version but prints the provider's deprecation warning.

Check <https://docs.cloud.google.com/kubernetes-engine/docs/release-notes>
for each channel's current default. Delete the legacy branch once no
supported channel default or explicit version can resolve below the floor.

## CI toolchain (`.github/workflows/terraform-tests.yml`)

| Tool | Current pin | Tier to bump |
| --- | --- | --- |
| Terraform CLI (`TF_VERSION`) | `1.16.6` | **Verification-required; bumped with a specific reason, not for currency alone.** A recent release, the same pin as terraform-aws-n8n and terraform-azurerm-n8n. Used by fmt, validate, and tflint, and repeated as the first entry of the `terraform` matrix axis in the `test-root` and `test` jobs; update those entries in the same change (matrix values cannot read `env`). |
| Terraform CLI floor (`terraform` matrix axis) | `1.13.0` | **Tracks `required_version`.** The `test-root` and `test` jobs run every suite on this version as well as on `TF_VERSION`, so the declared minimum stays tested. The floor is `>= 1.13` because `postgres_password_write_only`'s ephemeral variable and write-only argument need 1.11 (see `CHANGELOG.md`, 0.2.0), and `terraform test` on 1.12 and older leaks about one provider process per `run` block until the command exits (n8n-io/terraform-google-n8n#30), which 1.13.0 does not. Change it only together with `required_version` in `versions.tf` and in every example under `examples/`. `modules/controllers` and its `examples/direct-use` keep their own `>= 1.9` floor. |
| tflint (`TFLINT_VERSION`) | `v0.64.0` | Minor-required: re-run `tflint --init` and the full target matrix; a new ruleset version can add a rule that fails a previously-clean target |
| checkov (`bridgecrewio/checkov-action` ref) | `v12.3126.0` (bundles checkov `3.3.20`) | Verification-required: re-run the curated baseline (`tests/scripts/check-checkov.sh`, both passes) and update the referenced verification report if the finding set changes |
| terraform-docs (`TERRAFORM_DOCS_VERSION`) | `v0.24.0` | Patch-safe; re-run `terraform-docs --output-check .` at every target after bumping, since output formatting can shift |
| markdownlint-cli2 (`MARKDOWNLINT_VERSION`) | `0.23.2` | Minor-required: re-run `markdownlint-cli2` on the linted files; a new release can add or tighten a rule |
| Helm CLI (`HELM_VERSION`, `chart-render` and `helm-render` jobs) | `v4.3.0` | Minor-required: re-run `tests/scripts/check-n8n-chart.sh` and `tests/scripts/check-helm-render.sh`; bump both jobs' pins together |

## Keeping this table honest

`tests/scripts/check-version-drift.sh` reports, but never auto-bumps, the
provider and chart pins above. A provider counts as drift only when its
latest release falls outside the constraint in the table: `~> 3.0` against
3.3.0 is `OK`, `~> 6.23` against 8.x is `DRIFT`. So `OK` means the
constraint admits the latest release, not that the lock file or any caller
uses it. A constraint the script cannot evaluate (for example a prerelease
constraint) is reported as `ERROR` and makes the script exit 2, like a
failed lookup; prerelease registry releases are skipped, not reported. The
chart pins are exact, so any newer chart release is drift. The CI toolchain
pins (`TF_VERSION`, `TFLINT_VERSION`, `TERRAFORM_DOCS_VERSION`,
`MARKDOWNLINT_VERSION`, `HELM_VERSION`, the `bridgecrewio/checkov-action`
ref) are exact too. `TF_VERSION`, `TFLINT_VERSION`, `TERRAFORM_DOCS_VERSION`
and `HELM_VERSION` are compared against their repositories' latest GitHub
release, and `MARKDOWNLINT_VERSION` against the npm registry, where CI
installs it (the project publishes no GitHub Releases). The GitHub lookups
send `GH_TOKEN` (else `GITHUB_TOKEN`) when set, on curl's standard input and
to `api.github.com` only. A non-200 response prints its HTTP status to stderr (`HTTP none`
for a failed transfer), which the weekly workflow captures into the tracking
issue. `HELM_VERSION` is set in two jobs; if they differ the script reports
an `ERROR` instead of picking one. The checkov action ref is compared
against the action's highest `vX.Y.Z` tag (`git ls-remote`; the action no
longer publishes GitHub Releases).
It is not a CI gate by
default (see the weekly `version-drift.yml` workflow); a stale entry here is
still possible between its runs. When you bump a pin by hand, update this
table in the same change.

The constraint evaluator (`tests/scripts/lib/constraints.sh`) supports a
narrow grammar: comma-separated `~>`, `>=`, `>`, `<=`, `<`, `!=`, `=` or a
bare version, over numeric `N[.N[.N]]` versions. Terraform's documentation
says an exact constraint (`=` or a bare version) cannot be combined with
other conditions. The evaluator does not enforce that, and accepts
`= 1.2.3, >= 1.0`, as `terraform init` does.

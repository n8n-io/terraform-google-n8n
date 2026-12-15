# Changelog

All notable changes to this module are documented here. The format
follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and
this project adheres to the stability contract in
[README.md, Stability & versioning](./README.md#stability--versioning).

## [Unreleased]

### Added

- `tests/scripts/check-version-drift.sh` (contributor tooling, no module
  change) now reports the CI toolchain pins in
  `.github/workflows/terraform-tests.yml`: `TF_VERSION`, `TFLINT_VERSION`,
  `TERRAFORM_DOCS_VERSION` and `HELM_VERSION` against their latest GitHub
  releases, `MARKDOWNLINT_VERSION` against the npm registry (where CI
  installs it), and the `bridgecrewio/checkov-action` ref
  against the action's highest `vX.Y.Z` tag (the action no longer publishes
  GitHub Releases). A failed lookup is an `ERROR`, as for the other pins, and
  `HELM_VERSION` values that differ between jobs are an `ERROR`. The weekly
  `version-drift.yml` workflow passes its token as `GH_TOKEN`; the script
  sends it (or `GITHUB_TOKEN`) to `api.github.com` only, on curl's standard
  input rather than its command line, ignores `~/.curlrc` and redirects, and
  prints a non-200 status to stderr (`HTTP none` for a failed transfer).
  The workflow checks out with `persist-credentials: false`, so the checkov
  `git ls-remote` lookup is anonymous too.
  `tests/scripts/test-version-drift-tags.sh` covers the lookup against a stub
  `curl` and a retried request against real `curl` on a loopback server, and
  the workflow pin parsers against a fixture. Same lookup hardening as terraform-aws-n8n #232 and
  terraform-azurerm-n8n #108.

- `create_kubernetes_resources` (bool, default `true`): infrastructure-only
  mode. Set to `false` and Terraform provisions Google Cloud resources only
  and never calls the Kubernetes API, so no `kubernetes`, `helm` or `kubectl`
  provider needs configuring; you install KEDA and n8n with your own tooling
  (Helm, Argo CD, Flux). The Helm values move verbatim into one local read by
  the release and by the new sensitive output `n8n_helm_values`, next to
  `n8n_chart_repository` and `n8n_chart_version`; the release's two plan-time
  preconditions (worker-pool chart support, n8n 3.x image) are mirrored on
  `n8n_helm_values`, so they still apply with no release. The mode overrides
  `install_keda` (waiving `existing_keda_prerequisites_attestation`),
  `create_pd_balanced_storage_class`, `create_namespace`, the
  webhook HPA and PodDisruptionBudget toggles, `redis_exporter_enabled` and
  every Secret-creating toggle, silently. The static IP, Cloud DNS records,
  certificate material and Cloud Armor policy stay module-managed and keep
  following `create_ingress` (as on Azure; unlike AWS). In the mode the
  operator owns every Secret the values reference, and the module rejects (hard
  validation) a literal `n8n_license_key`, `n8n_encryption_key`,
  `redis_password`, `n8n_database_password` and `gcs_hmac_secret`, since
  nothing would read them back out of Terraform state (the last three only on
  their external paths). No license input is required in the mode: with
  neither `n8n_license_key_secret_ref` nor `n8n_license_cert_secret_ref` set,
  the values name the operator-created `n8n-license-secret` (key
  `license-key`), as in the AWS and Azure modules. Plan-time warnings flag
  `ingress_annotations` and `existing_keda_prerequisites_attestation` as
  ignored in the mode, and the Cloud SQL restore/clone warning tells you to
  put the original encryption key in the core Secret you create. New outputs:
  `n8n_backendconfig_manifest`, `n8n_frontendconfig_manifest`,
  `n8n_managed_certificate_manifest` and
  `n8n_keda_trigger_authentication_manifest` (the exact objects the module
  applies), `n8n_secret_names`, `n8n_service_account_name`, `static_ip_name`,
  `ssl_certificate_name`, `cloud_armor_policy_name`, `redis_auth_string`,
  `redis_server_ca_pem` and `n8n_ca_bundle_pem`. New
  `examples/infrastructure-only` and
  [`docs/infrastructure-only.md`](./docs/infrastructure-only.md). Ports
  terraform-aws-n8n#217 and terraform-azurerm-n8n#102.
  **Upgrade note:** `helm_release.n8n`, `random_password.task_runner_token`
  and `kubernetes_secret_v1.n8n_task_runner_token` gain a `count`, so their
  addresses become `[0]`; `moved` blocks in `refactoring.tf` cover all three
  and an existing deployment plans no change. Do not set
  `create_kubernetes_resources = false` on a running deployment: Terraform
  would uninstall n8n and delete the namespace and the Secrets it created.
- `n8n_helm_atomic` (bool, default `false`): sets `atomic` on the n8n Helm
  release; `cleanup_on_fail` is always `false`. Before this input the
  release was always `atomic = true, cleanup_on_fail = true`. An automatic
  rollback restores the previous Kubernetes objects but never the database,
  so once a newer n8n has migrated it (as n8n 3.0's first start does), the
  old release can start against a schema it cannot run on. Ports
  terraform-aws-n8n#224. The upgrade guide now has step-by-step rollback
  instructions (stop all n8n pods, restore the database, apply the previous
  module version, resume the workers), verified end to end in a live
  test. See
  [`docs/upgrading-n8n.md`](./docs/upgrading-n8n.md#rolling-back-to-n8n-2x).
- `n8n_pruning_enabled` (bool, default `true`): maps to the chart's
  `executions.pruning.enabled` (`EXECUTIONS_DATA_PRUNE`). Chart 2.0 computes
  `EXECUTIONS_DATA_PRUNE` from this value and fails the render on a
  duplicate, so this is now the only way to turn pruning off. Ports
  terraform-aws-n8n#224.
- **Breaking:** `n8n_chart_version` now rejects any chart below major 2 at
  plan time (a new `validation` block), not just a soft warning in the
  variable description. The module sends n8n's environment through chart
  2.0's `env.shared`/`env.worker` maps unconditionally; a chart 1.x ignores
  both in favor of its own pre-2.0 `config.extraEnv` list, so every
  setting the module delivers through those maps would be silently
  dropped and n8n would start misconfigured. Chart 1.x is unsupported. Mirrors
  terraform-aws-n8n#206 and terraform-azurerm-n8n#91. **Known limitation:**
  `examples/worker-pools` cannot currently be deployed as a result: its
  feature (`queueMode.workerGroups`, n8n-io/n8n-hosting#189) exists only on
  the chart's `preview/worker-pools` branch, which predates chart 2.0's env
  model and has not been rebased onto it, so no chart build both renders
  the feature and clears this new floor. An existing `n8n_worker_pools`
  deployment has no in-place upgrade path and no workaround: stay on module
  `0.2.0` until a chart 2.x build that renders `queueMode.workerGroups` is
  published. See `examples/worker-pools/README.md`.
- **Breaking:** `n8n_chart_version` also rejects the `2.0.0-rc.N` release
  candidates. They clear the major-2 floor but run n8n 2.x by default
  (`2.0.0-rc.2`: appVersion `2.47.4`) and do not render the values the
  stable `2.0.0` chart settled on. Use `2.0.0` or later. Same rule as
  terraform-aws-n8n.
- `n8n_otel_exporter_otlp_headers_secret_ref` and
  `n8n_log_streaming_destinations_secret_ref` (`{ name, key }`, `key`
  defaulting to `headers` and `destinations`): Secret-reference
  alternatives to `n8n_otel_exporter_otlp_headers` and
  `n8n_log_streaming_destinations`, each mutually exclusive with its
  literal input. Chart 2.0 renders literal `env.shared` values into the n8n
  env ConfigMap, so those credential-bearing values became readable by
  anyone who can read ConfigMaps in the namespace. A reference renders as a
  `secretKeyRef`, which the chart keeps in each container's `env` list, and
  the value never enters Terraform state or the Helm release. The OTLP input
  matches terraform-aws-n8n's name and shape. See
  [`docs/upgrading-n8n.md`](./docs/upgrading-n8n.md#credential-bearing-env-values-move-to-secret-references).
- CI's new `helm-render` job runs `tests/scripts/check-helm-render.sh`,
  which renders `local.n8n_helm_values` (`n8n.tf`) with `helm template`
  against the pinned chart: for thirteen input combinations of the module
  itself (`tests/helm-render.tftest.hcl`) and for `examples/small` and
  `examples/medium` as real callers. Chart 2.0's strict values schema means
  a retired or misspelt key now fails here instead of at apply. No change
  for callers.
- `gke_maintenance_recurring_window` and `gke_maintenance_exclusions` confine
  non-emergency GKE node and control-plane maintenance to a caller-chosen
  window and/or hold it off entirely across a specific period, instead of
  landing whenever GKE schedules it (a node-pool upgrade surges and drains
  pods, restarting n8n's main, worker, and webhook-processor pods). Both
  default to a shape (`null` / `[]`) that renders no `maintenance_policy`
  block, so existing deployments see no plan change until set. These
  validations only apply when the module manages the cluster (`create_gke
  = true`); with `create_gke = false` the inputs are ignored, with the
  existing `gke_tuning_ignored_when_existing` check now also warning on
  these two when set alongside a customer-managed cluster.
  Timestamps must be UTC (ending in `Z`) with `end_time` after `start_time`.
  Exclusions require `gke_maintenance_recurring_window` to be set, because
  the google provider rejects a `maintenance_policy` with exclusions but no
  window. Exclusion names must be unique, and GKE's limits are checked at plan time:
  at most 20 exclusions, at most 3 with scope `"NO_UPGRADES"` (the default),
  and at most 90 days for each `"NO_UPGRADES"` exclusion. To remove
  exclusions, set `gke_maintenance_exclusions = []` and apply before you
  clear the window: clearing both in one apply leaves the cluster's existing
  exclusions in place, and the next plan shows no changes, so only `gcloud`
  reveals them (see `docs/troubleshooting.md` for the recovery). Exclusions only delay upgrades: once a minor's
  standard support (or, on `EXTENDED`, extended support) ends, GKE forces
  the upgrade, and an active `"NO_UPGRADES"` exclusion can defer that by at
  most 90 days.
  See "Seeing and delaying an upcoming GKE upgrade" in
  `docs/troubleshooting.md`. Closes n8n-io/terraform-google-n8n#60.

### Changed

- **Breaking: `postgres_version` now defaults to `POSTGRES_18` (was
  `POSTGRES_16`;
  [#71](https://github.com/n8n-io/terraform-google-n8n/issues/71)).** n8n
  3.x, the default since chart `2.0.0`, logs that PostgreSQL 16 is outside
  its supported range. 18 matches `terraform-aws-n8n`. The google provider
  sends a `database_version` change as an in-place update, so an existing
  module-managed instance (`create_postgres_instance = true`) that never set
  `postgres_version` would get Cloud SQL's in-place major version upgrade on
  its next apply, with downtime. Pin `postgres_version = "POSTGRES_16"` in
  the `module "n8n"` block before upgrading the module, and upgrade
  deliberately later. External databases (`create_postgres_instance =
  false`) are not affected. A restore or clone from a `POSTGRES_16` source
  instance now needs `postgres_version = "POSTGRES_16"` too, or the plan
  fails on the existing version-match precondition. See
  [`docs/upgrading-n8n.md`](./docs/upgrading-n8n.md#moving-to-the-postgresql-18-default).
- `kubernetes_ingress_v1.n8n`'s delete timeout is now 20 minutes (was 5).
  GKE keeps the Ingress behind a finalizer until it has removed the load
  balancer, which can take longer than 5 minutes, so the first
  `terraform destroy` could fail with `Ingress ... still exists` and need a
  re-run. As with the namespace timeout below, `terraform destroy` uses the
  timeout stored in state, so an existing deployment must run
  `terraform apply` once to use the new timeout. That apply plans an in-place
  update of the Ingress (`timeouts`), and the Kubernetes provider sends the
  whole object, which removes the finalizer, and can remove controller
  annotations that are not in the module's configuration, until GKE's
  controller adds them back. Run it as a
  normal upgrade, separate from teardown, or confirm the finalizer is back
  before destroying (see `docs/destroy-cleanup.md`).
- `kubernetes_namespace.n8n`'s delete timeout is now 10 minutes (was 2).
  GKE removes load-balancer backend objects while the namespace terminates,
  which can take longer than 2 minutes. `terraform destroy` uses the
  timeout stored in state, so an existing deployment must run
  `terraform apply` once before destroying; the apply plans an in-place
  update of the namespace that stores the new timeout. If a destroy still
  ends with `context deadline exceeded` on the namespace, re-run
  `terraform destroy`.

- **Breaking:** `gke_release_channel`'s default changed from `"REGULAR"` to
  `"STABLE"`. `STABLE` reaches a given Kubernetes minor later than
  `REGULAR`, after `REGULAR` has already run it, leaving more time to check
  the pinned `keda_chart_version` and `n8n_chart_version` against each minor
  before it reaches production.

  **Upgrade note:** moving to a slower channel is documented by Google as
  not a downgrade, and GKE allows it only when the target channel offers
  the control plane's current *minor* version; otherwise the channel change
  is rejected. In that case, add a `"NO_MINOR_UPGRADES"` exclusion (with
  `gke_maintenance_recurring_window` set, which exclusions require) whose
  `end_time` covers the whole wait, since GKE can move the cluster to a
  newer minor once it passes, wait until `STABLE` offers the cluster's
  minor, then switch, or set
  `gke_release_channel = "REGULAR"` for now. A live check on a cluster whose exact
  version was not in `STABLE`'s valid-version list (same minor, newer patch)
  accepted `REGULAR` to `STABLE` as an in-place change with no version
  change; a minor the slower channel does not offer at all was not
  exercised. See "Switching gke_release_channel to a slower channel on an
  existing cluster" in `docs/troubleshooting.md`.
  Callers who want to keep the previous default's upgrade timing must set
  `gke_release_channel = "REGULAR"` explicitly before applying this version.

- **Breaking:** `gke_release_channel` no longer accepts `"UNSPECIFIED"` (the
  deprecated "no channel" option); it now validates at plan time and only
  accepts `"RAPID"`, `"REGULAR"`, `"STABLE"`, or `"EXTENDED"`. A caller
  relying on `"UNSPECIFIED"` to pin a version must pick a channel and use
  `gke_maintenance_exclusions` (`scope = "NO_MINOR_UPGRADES"` or
  `"NO_MINOR_OR_NODE_UPGRADES"`), together with the
  `gke_maintenance_recurring_window` that exclusions require, to hold it
  for a limited period instead.
  The hold is not indefinite: once the minor's support ends, GKE forces the
  upgrade, and a `"NO_UPGRADES"` exclusion can defer that by at most 90
  days. `EXTENDED` is now documented: it gives a minor about 10 more months
  of security patches past standard support, and adds a per-cluster fee
  while the cluster's minor is in that extended support period. GKE starts
  moving clusters to the next minor about 2 months before extended support
  ends, unless an exclusion holds the minor. This and the
  `gke_min_master_version`, maintenance-window, and exclusion validations
  below apply only when the module manages the cluster (`create_gke =
  true`); with `create_gke = false` these inputs are ignored, and
  `gke_tuning_ignored_when_existing` warns instead of a hard plan error.

- `gke_min_master_version` now validates at plan time: it must be empty,
  `null`, GKE's `"latest"` or `"-"` alias, or a version like `"1.34"` or
  `"1.34.5-gke.1234"`. Malformed values, which would fail at apply against
  the GKE API, are now rejected at plan time.

- `keda_chart_version` and `n8n_chart_version`'s descriptions now note that
  GKE moves the cluster's Kubernetes minor on `gke_release_channel`'s own
  schedule, independent of these pins, so review them on each GKE upgrade,
  not only when deliberately bumping the chart.

- `SUPPORT.md` now opens with the same support statement as the
  terraform-aws-n8n and terraform-azurerm-n8n READMEs: the module is open
  source, maintained by the n8n Solutions team, and not covered by n8n's
  enterprise support. Bug triage stays best-effort with no SLA.
- `n8n_kube_svc_account` is now validated at plan time: it must be a valid
  Kubernetes ServiceAccount name (a DNS-1123 subdomain of 253 characters or
  fewer), and 248 characters or fewer while `n8n_image_pull_secrets` is
  set, because the module then creates `<n8n_kube_svc_account>-pull`. A
  name that fails either rule already failed at apply time.
- **Breaking:** `n8n_task_runner_timeout` now defaults to `null` (was
  `300`). The module then sends no `N8N_RUNNERS_TASK_TIMEOUT`, and n8n's
  own default applies: 60 seconds on n8n 3.x, down from n8n 2.x's 300.
  Set `300` to keep the old limit. While set, the value now also reaches
  the task-runner sidecar's own `env.taskRunner` map, because the runner
  applies the limit too and `env.shared` does not reach it. Ports
  terraform-aws-n8n#224.
- **Breaking:** `n8n_execution_concurrency_limit` now defaults to `-1`
  (was `100`) and is emitted as `N8N_CONCURRENCY_PRODUCTION_LIMIT` in the
  chart's `env.worker` map, only while not `-1`. Chart 2.0 removed
  `executions.concurrency.productionLimit` (the key this module previously
  sent, which chart 2.0 rejects outright), so this is now a literal env var
  reaching workers alone, not main or webhook-processor pods. At `-1`,
  worker concurrency comes from `n8n_worker_concurrency` when set, or
  otherwise from n8n's own default of 10 concurrent executions per worker,
  down from the `100` this module previously pinned. Set `100` to keep the
  old ceiling. `N8N_CONCURRENCY_PRODUCTION_LIMIT` is now also reserved in
  `local.n8n_managed_env_names` whenever this is not `-1`:
  `n8n_extra_env`/`n8n_worker_extra_env`/a worker pool's `extra_env` reject
  that literal name then, since the module's own `env.worker` merge would
  otherwise silently override a caller entry instead of letting it conflict
  loudly. Ports terraform-aws-n8n#206.
- **Breaking:** `n8n_worker_concurrency` now defaults to `null` (was
  `10`) and is rendered as `queueMode.workerConcurrency` only when set. It
  can no longer be combined with `n8n_execution_concurrency_limit`: a plan
  that sets both (limit not `-1`) fails validation. Keep one: the limit
  caps every worker, or `n8n_worker_concurrency` with the limit at `-1`
  sets an explicit concurrency on the default worker Deployment (not worker
  pools). While it is set, `N8N_CONCURRENCY_PRODUCTION_LIMIT` is reserved
  in `n8n_extra_env`/`n8n_worker_extra_env`/a worker pool's `extra_env`.
  The module-wide mutual exclusion matches terraform-aws-n8n. With a 0.2.0
  configuration that sets `n8n_worker_concurrency` but not the limit, the
  default worker Deployment now runs at that value instead of the old
  default limit of `100`. See
  [`docs/upgrading-n8n.md`](./docs/upgrading-n8n.md#n8n_worker_concurrency-and-n8n_execution_concurrency_limit-are-mutually-exclusive)
  for how to keep your 0.2.0 concurrency.
- **Breaking:** the task runner auth token (`taskRunners.authToken`) now
  reaches the chart through a dedicated, always-created
  `kubernetes_secret_v1.n8n_task_runner_token` (key
  `N8N_RUNNERS_AUTH_TOKEN`) referenced via `existingSecret`/
  `existingSecretKey`. Chart 2.0 removed `taskRunners.authToken.value`
  (`values.schema.json`), so the literal `random_password.task_runner_token`
  value this module previously sent directly is no longer a valid chart
  value; the token itself does not change. Ports terraform-aws-n8n#206/#223.
- **Breaking:** `n8n_task_runner_python_enabled` must now be `true`; `false`
  fails the plan. Chart 2.0 removed `taskRunners.nativePythonRunner`, the
  chart value this input used to map to, so there is no longer a way to
  disable the native Python runner through this module. Use a task-runner
  image that omits Python instead (`n8n_task_runner_image_repository` /
  `n8n_task_runner_image_tag`). Ports terraform-aws-n8n#206.
- **Breaking:** default `n8n_chart_version` moves to `2.0.0`, tracking
  n8n-hosting's chart 2.0 line, shipped as the tagged
  [`v2.0.0`](https://github.com/n8n-io/n8n-hosting/releases/tag/v2.0.0)
  release. This module drops chart 1.x support with this release:
  there is no dual 1.x/2.x code path, and a chart pinned below `2.0.0` is
  unsupported. Internally the module now folds `n8n_extra_env`,
  `n8n_worker_extra_env`, and `n8n_worker_pools[*].extra_env` into the
  chart's per-component `env.shared`/`env.worker` maps instead of
  `config.extraEnv`/`queueMode.workerExtraEnv`
  ([n8n-hosting#250](https://github.com/n8n-io/n8n-hosting/pull/250));
  these module inputs keep the same `{ name, value }` shape, so this is an
  internal rendering change, not an interface change. The module-managed
  chart now reads only `N8N_ENCRYPTION_KEY` from the core Secret;
  `N8N_HOST`, `N8N_PORT`, and `N8N_PROTOCOL` are no longer read from it
  (the module already sets explicit public URLs). The module-managed core
  Secret still carries all three keys, unchanged, because Terraform
  updates it before the Helm upgrade and chart 1.x pods that start during
  the upgrade (a restart, a scale-up, or a rollback) read them as required
  keys. Keep them in a caller-owned `existing_n8n_core_secret_name` Secret
  too. Same approach as terraform-aws-n8n and terraform-azurerm-n8n. Every n8n pod rolls once on this
  upgrade because its environment moves into the chart's new
  per-component ConfigMaps. Also verified against every other chart-2.0
  change merged alongside #250: native `imagePullSecrets` (#180, which this
  module deliberately does not use, see the next entry), workers/webhook processors starting through the image
  entrypoint (#241), worker probes moving to the queue health endpoint
  (#233), and the chart failing the render on a retired values key (#247);
  this module's rendered values hit none of the retired keys.
  **`terraform plan` also now fails when `n8n_image_tag` pins an n8n
  version below 3.0**, whenever the pinned `n8n_chart_version` is major 2
  or higher (a precondition on `helm_release.n8n`; chart major 1 is
  rejected by `n8n_chart_version` validation, including the
  `examples/worker-pools` preview build): chart 2.0 configures task runners the way n8n 3.x
  expects, and an n8n 2.x main stops at startup with a missing runner
  token. An unset `n8n_image_tag` is never checked, since the chart's own
  n8n 3.x `appVersion` then applies. Ports terraform-aws-n8n#206. See
  [`docs/upgrading-n8n.md`](./docs/upgrading-n8n.md#moving-from-chart-1x-to-20)
  for the full contract. Verified by rendering the module's values against
  the real `v2.0.0` tag (`N8N_CHART_DIR`), and confirmed on a live GKE
  cluster: with `n8n_image_tag` unset, the upgraded release ran the
  chart's own n8n `3.4.1` `appVersion` (`helm list`), the path this
  precondition leaves unchecked.
- **Breaking:** the module no longer sets `pdb.enabled`/`pdb.minAvailable` on
  the chart's main Helm values; chart 2.0 gates its own main
  `PodDisruptionBudget` on whether main can run more than one pod
  ([decision 0004](https://github.com/n8n-io/n8n-hosting/blob/main/charts/n8n/decisions/0004-pdb-needs-a-second-main-pod.md)),
  so the chart's default (`pdb.enabled: true`, `pdb.minAvailable: 1`) now
  achieves natively what the module previously set
  `pdb.minAvailable = 0` for: at one main replica the chart renders no PDB
  at all, so a node drain can still evict the sole main pod; multi-main
  keeps the chart's `minAvailable: 1` floor unchanged. No module action is
  needed in either topology. See
  [`docs/upgrading-n8n.md`](./docs/upgrading-n8n.md#main-poddisruptionbudget-follows-the-chart).
- `n8n_image_pull_secrets` keeps the module-managed ServiceAccount
  takeover on chart 2.0: the module still creates
  `<n8n_kube_svc_account>-pull` with the pull secrets attached, and the
  Workload Identity binding still targets it. Chart 2.0 can render
  `imagePullSecrets` itself
  ([n8n-hosting#180](https://github.com/n8n-io/n8n-hosting/pull/180)), but
  switching to it changes the pods' ServiceAccount, and with it their
  Workload Identity principal. A live upgrade test measured up to about 3
  minutes 43 seconds in which running pods got no Google credentials,
  because Terraform deletes the old account and replaces the binding before
  Helm replaces the pods. Keeping the takeover means upgrading a deployment
  that already sets `n8n_image_pull_secrets`, and keeps it set, changes
  neither the ServiceAccount nor its binding. Same design as
  terraform-aws-n8n. See
  [`docs/upgrading-n8n.md`](./docs/upgrading-n8n.md#image-pull-secrets-keep-the-module-managed-serviceaccount).
- `existing_n8n_core_secret_name` no longer requires
  `n8n_license_key_secret_ref`. That requirement was a module-invented rule,
  not a chart one: the chart's only license/Secret-name rule is that
  `license.activationKey` and `secretRefs.existingSecret` must not name the
  same Secret, and this module never sets `license.activationKey` (a direct
  `n8n_license_key` always wraps into the module's own
  `kubernetes_secret.n8n_license`, read via `license.existingSecret`).
  `existing_n8n_core_secret_name` and a direct `n8n_license_key` now plan
  cleanly together; `n8n_license_key` and `n8n_license_key_secret_ref`
  remain mutually exclusive. See
  [`docs/upgrading-n8n.md`](./docs/upgrading-n8n.md#license-no-longer-requires-its-own-secret-alongside-an-existing-core-secret).

- **Breaking:** the `hashicorp/google` and `hashicorp/google-beta` floor
  is now `~> 8.9` (was `~> 8.0`), in the root module and every example.
  From provider 8.9.0, `remove_default_node_pool` is deprecated.
  `google_container_cluster.n8n` now uses the replacement: it creates the
  cluster without a default node pool (no `remove_default_node_pool`,
  `initial_node_count`, or cluster-level `node_config`) when the
  control-plane version is known to be `1.36.4-gke.1469000` or later, the
  minimum GKE needs for that. A set `gke_min_master_version` decides on
  every channel, because the provider creates the cluster at that version.
  With it empty, `null`, or `"-"`, `REGULAR`, `RAPID`, and `EXTENDED` use
  the new shape and `STABLE` (the default) keeps the legacy
  create-then-delete shape, whose default version was below the minimum
  when checked. The legacy shape still prints the provider's deprecation
  warning in `terraform plan`. `initial_node_count` is now in
  `lifecycle.ignore_changes`, so moving an existing cluster between shapes
  never plans a replacement (n8n-io/terraform-google-n8n#55).

  **Upgrade note:** change a root-module constraint only if it admits no
  version from 8.9.0 up to 9.0.0 (`~> 8.0` already works), then run
  `terraform init -upgrade` so the lock file selects 8.9.0 or later for
  both providers, and review the whole lock file diff. An existing cluster
  that moves to the new shape plans one in-place change,
  `remove_default_node_pool = true -> null`, and no replacement (verified
  live from a cluster created on provider 8.7.0). An existing cluster that
  stays on the legacy shape, such as `STABLE` with no
  `gke_min_master_version`, has no default node pool change. Rolling back
  the module plans a cluster replacement when state stores
  `initial_node_count = 0` (a cluster created in the new shape);
  `gke_deletion_protection` blocks that by default, so read the plan and
  stop on any replacement. See "Google provider floor
  raised to ~> 8.9" in `docs/upgrading-n8n.md`.

### Removed

- **Breaking:** `n8n_worker_pools[*].concurrency` is removed. Chart 2.0
  fails the render if a worker's `--concurrency` flag is set together with
  `N8N_CONCURRENCY_PRODUCTION_LIMIT` in queue mode, which this module always
  runs, and n8n applies the production limit as each worker's concurrency
  directly in that case. Pools no longer inherit `n8n_worker_concurrency`
  either. The module sends `n8n_execution_concurrency_limit` only in
  `env.worker`, which the only published pool chart build (a pre-2.0
  preview) ignores, so pools run at n8n's own default of 10 unless a
  pool's own `extra_env` sets `N8N_CONCURRENCY_PRODUCTION_LIMIT`.
  terraform-aws-n8n still has a per-pool
  concurrency field. See
  [`docs/upgrading-n8n.md`](./docs/upgrading-n8n.md#n8n_worker_concurrency-and-n8n_execution_concurrency_limit-are-mutually-exclusive).

### Fixed

- The `image_pull_secrets_need_a_custom_image` check no longer warns when
  only the task-runner image is private (`n8n_task_runners_enabled = true`
  with `n8n_task_runner_image_repository` set). Following the old warning
  and clearing `n8n_image_pull_secrets` broke the runner sidecar's image
  pulls. (#72)

- `examples/split-ingress`: `terraform destroy` no longer fails on the first
  run with `resourceInUseByAnotherResource` for the proxy-only subnet.
  Terraform now creates the proxy-only subnet before the private Ingress and
  destroys it afterward (so the Ingress, and GKE's cleanup of the internal
  load balancer, finish before the subnet is deleted). No state migration
  required.
- External Redis with `redis_username` but no password and no TLS now gets the
  KEDA `TriggerAuthentication` (`n8n-redis-auth`), and the default worker's and
  worker pools' triggers reference it, so KEDA receives the same username as
  n8n. KEDA 2.21 (the `keda_chart_version` default) sends no Redis `AUTH`
  for a username without a password, so on this path the scaler does not
  authenticate: scaling works only if Redis lets an unauthenticated
  connection read the queue keys. For KEDA to authenticate as the named ACL
  user, give that user a password and set `redis_password_secret_ref` (or
  `redis_password`).
  With `create_kubernetes_resources = false` and
  `n8n_worker_keda_enabled = true`, `n8n_keda_trigger_authentication_manifest`
  is no longer null on that path: create the `n8n-redis-username-secret`
  Secret (key `username`), then apply the manifest. No state migration
  required.
- External Redis with `redis_username = ""` is now treated as unset, like
  `null`. Before, it created an empty username Secret, and with the entry
  above it would also have created a `TriggerAuthentication` for it. On
  upgrade, Terraform deletes that empty `n8n-redis-username-secret` and the
  `redis_username` output changes from `""` to `null`. No state migration
  required.
- `tests/scripts/smoke-test.sh` now loads the `.env` in the Terraform
  directory (`TERRAFORM_DIR`, or the directory you run it from) before the
  one next to the script (it loads only the first it finds). A `tests/scripts/.env` left over from another deployment no longer
  shadows the example's own `N8N_API_KEY`.
- `taskRunners.broker.listenAddress` and `taskRunners.nativePythonRunner`
  (both retired by chart 2.0's `values.schema.json`) are no longer sent to
  the chart; the module's rendered values now actually
  render against `v2.0.0` instead of failing the apply. `taskRunners.broker`
  still sets `port`; the broker always listens on localhost, which the
  retired key cannot change anyway.
- `tests/scripts/smoke-test.sh`'s main-topology detection
  (`N8N_MULTI_MAIN_SETUP_ENABLED`) now also reads the chart's bulk `envFrom`
  ConfigMaps (`n8n-main`, and the shared `n8n` ConfigMap for the
  single-main election-staging literal), not just an individual container
  `env` entry. Chart 2.0 moved every per-component env var into those
  ConfigMaps (n8n-io/n8n-hosting decisions/0012-env-as-per-component-maps.md);
  without this fix the script always fell back to its single-main branch
  against a real chart-2.0 deployment regardless of actual topology, so a
  genuine multi-main deployment failed the HPA/strategy/PDB assertions.
  Live testing of this PR against a real GKE cluster exposed the issue.
- **Slack and Telegram human-in-the-loop callbacks returned 404.** n8n
  2.32.0 and later serves them at `/webhook-waiting-slack` and
  `/webhook-waiting-telegram`. These are separate paths, which the
  `/webhook-waiting` prefix does not match, so the module-managed Ingress
  sent them to the main pods, where production webhooks are disabled. Approval buttons from a Slack or
  Telegram "Send and wait for response" node with a captured responder never
  resumed the execution. Both paths are now in `n8n_webhook_route_prefixes`
  and routed to the webhook processors. Ports terraform-aws-n8n#211/#212.

  The next apply updates the module-managed Ingress in place and adds two
  path rules per host (`n8n_fqdn` and every `n8n_additional_domains`
  entry). The five existing prefixes keep their backend, and the module
  replaces no resource. The two entries are appended to the list, so
  existing positions do not change. The list grows from five entries to
  seven, so a caller that asserts its exact length, or converts it to a
  fixed five-element type, needs updating. With `create_ingress = false`, a
  customer-managed ingress that iterates `n8n_webhook_route_prefixes` picks
  up both paths on the next apply; one that hardcodes the prefixes needs
  both paths added by hand. The paths assume n8n's default endpoint names;
  a caller that overrides `N8N_ENDPOINT_WEBHOOK_WAIT` must route the
  matching paths itself.

  Also corrected: `docs/customer-managed-infrastructure.md` and
  `docs/troubleshooting.md` said a webhook path routed to the main pods
  still served traffic; it never runs a workflow. The Istio example in
  `docs/istio-ingress.md` now matches each prefix family as `exact` plus a
  `prefix` ending in `/`, because a bare Istio string prefix such as
  `/webhook` also sent test webhooks (`/webhook-test`) to the webhook
  processors.

- `tests/scripts/smoke-test.sh` no longer skips the multi-main leader check
  on a healthy long-running deployment. The check scanned the main pod's
  last 100 log lines for `leader` or `leadership` messages, so old
  activity could scroll out of the window. It also missed output entirely
  with `n8n_log_level` above `info` or `n8n_log_output` set to `file`. The
  check now reads n8n's leader key (`<prefix>:main_instance_leader`) from
  Redis, inside a main pod with `kubectl exec`, using the pod's own Redis
  settings so the password never reaches your machine or the output. It
  warns when no leader key is observed after about 10 seconds, and warns
  as unverified when it cannot read the key (for example a TLS, AUTH, or
  `kubectl exec` failure). Ported from
  `terraform-aws-n8n` #221. No Terraform input, output, or resource
  changes. `tests/scripts/test-leader-probe.sh` adds offline regression
  coverage for the probe's Redis response and configuration handling
  (present/empty/unsafe key values, AUTH and SELECT accepted and
  rejected, a malformed reply, a TLS handshake against a plaintext
  listener, a refused connection, and the `*_FILE`/cluster-mode
  short-circuits).

## [0.2.0] - 2026-10-31

### Added

- `n8n_webhook_pdb_enabled` and `n8n_worker_pdb_enabled` (both default
  `true`) create PodDisruptionBudgets with `maxUnavailable = 1` for the
  webhook processor and default worker Deployments. The n8n chart renders a
  budget for the main pods only, so a GKE node-pool upgrade or other drain
  could stop every webhook processor and every worker at once. Uses
  `maxUnavailable` rather than `minAvailable` so a one-replica Deployment
  never blocks a drain, which also means each budget protects nothing until
  its Deployment runs two or more pods. `n8n_worker_pools` Deployments are
  not covered.
  Existing deployments gain both budgets on the next apply (two new
  resources). Ports terraform-aws-n8n#205.

  **Upgrade note:** before upgrading, run
  `kubectl get pdb -n <namespace> -o yaml` (namespace `n8n` unless you
  changed `n8n_kube_namespace`) and compare each budget's `spec.selector`
  with the labels of the webhook processor and worker pods. If a budget you
  already own selects those pods, set the matching `n8n_webhook_pdb_enabled`
  or `n8n_worker_pdb_enabled` to `false` and keep your own budget. When two
  budgets select the same pod, the Eviction API rejects every eviction of it,
  so `kubectl drain` and cluster autoscaler scale-down fail, and GKE
  node-pool surge upgrades stall until GKE's one-hour drain timeout forces
  the eviction (blue-green upgrades use their own timeouts). If a budget you own is
  named `n8n-webhook-processor` or `n8n-worker`, the apply fails with
  "already exists"; set the matching input to `false` as well. See
  `docs/upgrading-n8n.md`, "Moving from chart 1.15.0 to 1.16.0".

- `google_partner_attribution_label` sets the `goog-partner-solution` label,
  Google Cloud's partner consumption tracking label for Cloud Marketplace
  products. Prepared ahead of end-to-end testing: it defaults to empty
  (nothing is added) because n8n's Marketplace consumption tracking label,
  shown in Producer Portal, has not been agreed for use here yet; the default
  changes to that value once it is. Set, it reaches the module-managed
  resources that accept labels through `local.gcp_labels`, the
  module-managed GKE node VMs through `node_config.resource_labels` (GKE also
  propagates cluster labels to node VMs and attached disks, but only through
  an hourly background process; with `create_gke = false` the existing node
  pools are unchanged), the n8n main, worker and webhook-processor pod
  templates through the chart's `podLabels`, the Redis exporter pods, and
  disks provisioned through the module's pd-balanced StorageClass through a
  new `modules/controllers` input, `pd_disk_labels` (the PD CSI driver's
  `labels` parameter), also exposed as the new `modules/controllers` output
  `pd_balanced_storage_class_parameters`. The input owns the label: a
  `goog-partner-solution` key in `common_labels` is now ignored, whether or
  not the input is set, matching terraform-aws-n8n's `aws-apn-id` handling.
  Not labeled by Terraform: resources GKE creates outside Terraform for the
  Ingress (forwarding rules, backend services), and resources without a label
  argument (VPC, subnet, router, NAT, firewall). Upgrade note: at the default
  nothing changes, unless `common_labels` already contains
  `goog-partner-solution`, in which case that label is removed from the
  labeled resources, including the module node pool's Kubernetes node
  `labels`, which GKE applies by recreating the nodes (move the value to
  `google_partner_attribution_label` to keep it). Setting, changing or clearing the input with
  `create_gke = true` updates the node pool in place (its `resource_labels`
  and Kubernetes node `labels`), which GKE applies by recreating the nodes
  without respecting maintenance policies; it also rolls the n8n and Redis
  exporter pods, and replaces the pd-balanced StorageClass because its
  parameters are immutable (bound volumes keep working; disks already
  provisioned are not relabeled through the StorageClass).
  `google_container_cluster.n8n` ignores changes to its leftover default-pool
  `node_config.resource_labels`: GKE reports the module node pool's labels
  there, so the cluster would otherwise plan to strip the partner label on
  every run, and applying that fails with `Node pool "default-pool" not found
  on update`. A deployment that applied the label with an earlier commit of
  this change needs this fix before it can clear the label. After the label
  is cleared, Terraform state can still show it under the cluster's
  `node_config.resource_labels` while the live cluster is already clean:
  the cluster is updated and read back before the node pool update removes
  the label in GKE. The next plan shows this only as a refresh change with
  no planned actions, and the next apply saves the refreshed state.

- `n8n_extra_ca_pem`: trust a private or TLS-intercepting-proxy CA for
  n8n's outbound TLS. The module stores the PEM in a module-managed Secret,
  mounts it read-only at `/etc/n8n-certs/ca-bundle.crt` on the main, worker,
  and webhook-processor pods, and sets `NODE_EXTRA_CA_CERTS` to it. Node reads
  one file, so when `redis_transit_encryption_enabled = true` the Secret holds
  the Memorystore CA followed by the supplied PEM. Proxy routing itself
  (`HTTP_PROXY`/`HTTPS_PROXY`/`NO_PROXY`) stays in `n8n_extra_env`.
  `NODE_EXTRA_CA_CERTS` remains reserved against `n8n_extra_env`. A
  `checksum/extra-ca` pod annotation (sha256 of the bundle) rolls the three
  deployments when the CA changes. Setting it back to `null` deletes the
  Secret before Helm rolls the pods; `docs/tls-proxy.md` covers the effect on
  pods scheduled during the rollout and on a failed upgrade. The task-runner
  sidecar is not covered; see `docs/tls-proxy.md`.
- `n8n_proxy_hops`: sets `N8N_PROXY_HOPS` on every role for an inbound
  reverse proxy, WAF, or CDN in front of the ingress. The Google load balancer
  adds two `X-Forwarded-For` entries, so it counts as 2: the module-managed
  ingress alone is 2, and one customer proxy in front of it is 3. Without it
  n8n logs `ERR_ERL_UNEXPECTED_X_FORWARDED_FOR` and does not see the real
  client address. The count is only safe when every path to n8n crosses the
  same number of proxies; see `docs/tls-proxy.md`. Defaults to `null` (not
  set), unlike `terraform-aws-n8n` and `terraform-azurerm-n8n`, which default
  to 1: existing deployments do not change, and `N8N_PROXY_HOPS` stays usable
  through the extra-env inputs. It is reserved against `n8n_extra_env`,
  `n8n_worker_extra_env`, and pool `extra_env` only while this is set.
- `docs/tls-proxy.md`: outbound, inbound, and combined proxy setups, with the
  task-runner sidecar limitation.
- `docs/reference/task-runner-custom-ca/`: a live-proven reference for making
  the task-runner sidecar's JavaScript runner trust a private/proxy CA with a
  custom runner image (`n8n_task_runner_image_repository` /
  `n8n_task_runner_image_tag`) and a matching launcher configuration
  (`n8n_task_runner_custom_config`) that sets `NODE_EXTRA_CA_CERTS`. Includes a
  Dockerfile, production and verification launcher configs, a Terraform
  snippet, and a verification script. The Python runner is not covered.
- Every example now exposes `n8n_extra_ca_pem`, `n8n_proxy_hops`, and
  `n8n_extra_env` as passthrough variables, so a TLS-inspecting egress proxy or
  a proxy in front of the ingress can be used from any of them.
- `docs/build-time-decisions.md`: lists inputs that are hard or impossible to
  change after the first apply (GKE region, private nodes and control-plane
  CIDR, Dataplane V2, subnet and secondary ranges, the Private Services
  Access range, Cloud SQL region and CMEK, Memorystore tier, region, transit
  encryption and CMEK, GCS location, and the n8n encryption key), checked
  against `hashicorp/google` `v6.50.0`. A second table lists inputs that
  update in place but can still disrupt workloads (GKE node machine type and
  disk, Redis AUTH, Cloud SQL edition and private network, GCS CMEK, and the
  FQDN). Linked from README.md's day-2 operations section.
- `docs/shared-responsibility.md`: a single table summarizing what the
  module does versus what the caller owns across cluster security add-ons,
  network egress and DNS, edge protection, TLS, secrets and Terraform state,
  backup/restore, observability, upgrades, license, and quotas, linked from
  the README's "Out of scope" section.
- `docs/ingress-options.md`: when to pick GKE Gateway API, an internal
  Application Load Balancer, Istio/Cloud Service Mesh, or a third-party
  controller instead of the module's default native GKE Ingress, with
  dated, cited Google Cloud documentation references. It also covers what
  switching an existing deployment to `create_ingress = false` destroys
  (static IP, DNS records, certificates, and the module-created Cloud Armor
  policy when `ingress_source_cidrs` is set), the
  `BackendConfig`/`FrontendConfig` settings to review on a replacement
  ingress, and the proxy-only subnet that the internal and regional
  Application Load Balancers discussed there need but the module's VPC does
  not create. Linked from
  README.md's Architecture section and cross-linked from
  `docs/istio-ingress.md`; does not duplicate the routing contract already
  documented in `docs/customer-managed-infrastructure.md` and
  `docs/istio-ingress.md`.
- `redis_maxmemory_policy`: sets Memorystore's `maxmemory-policy` on the
  module-managed instance (default `"noeviction"`). The LFU policies
  (`volatile-lfu`, `allkeys-lfu`) need Redis 4.0 or later, so they are
  rejected at plan time with `redis_version = "REDIS_3_2"`. See the matching
  "Changed" entry for the new default.
- `db_postgresdb_ssl_reject_unauthorized` lets n8n validate the PostgreSQL
  server's certificate (`DB_POSTGRESDB_SSL_REJECT_UNAUTHORIZED=true`) on the
  external PostgreSQL path (`create_postgres_instance = false`) instead of
  the previously hardcoded `false`, which encrypted the connection but never
  validated it. Restricted to the external path: the module connects to its
  own Cloud SQL instance by private IP, and Google documents Cloud SQL
  hostname verification only by DNS name, so n8n's hostname check is
  expected to fail there; see
  [`docs/postgresql-tls.md`](./docs/postgresql-tls.md) for the full
  explanation and limits.
- `db_postgresdb_ssl_ca_pem` takes the PEM-encoded CA bundle to trust for
  that verification (same input name as terraform-aws-n8n). The module
  passes it, whitespace-trimmed, to the n8n chart's `database.ssl.ca`, which
  the chart renders as `DB_POSTGRESDB_SSL_CA` for the main, worker, and
  webhook-processor pods. Because the CA is part of the Helm release, a CA
  change rolls the pods; if a failed upgrade's atomic rollback succeeds, the
  previous CA is restored (the design of terraform-azurerm-n8n and
  terraform-aws-n8n#178). Two new `check` warnings cover a CA that is
  ignored because verification is off, and `NODE_TLS_REJECT_UNAUTHORIZED=0`
  in an extra env input turning verification off when no CA is supplied.
- `postgres_ssl_mode` lets the module-managed Cloud SQL instance reject
  unencrypted connections outright (`ip_configuration.ssl_mode =
  ENCRYPTED_ONLY`) instead of the previously hardcoded
  `ALLOW_UNENCRYPTED_AND_ENCRYPTED`. Default is unchanged, so existing
  deployments see no plan diff.
- A new opt-in input `postgres_connection_budget_check_enabled` (default
  `false`) gates a plan-time advisory
  `check.postgres_pool_size_fits_known_max_connections` (`checks.tf`) that
  warns when `db_postgresdb_pool_size` times the modeled main, worker
  (including `n8n_worker_keda_paused_replica_count` while paused),
  webhook-processor, and `n8n_worker_pools` replica ceilings would exceed
  the default `max_connections` Cloud SQL sets for the selected
  `postgres_machine_type`, derived from
  [Google's published memory-to-`max_connections` table](https://cloud.google.com/sql/docs/postgres/flags).
  `db-f1-micro` and `db-g1-small` match directly, `db-custom-<vcpus>-<memory_mb>`
  shapes derive memory from the name, and `db-perf-optimized-N-<vcpus>`
  shapes use Google's N2 memory table. It stays silent for other shapes (for
  example `db-perf-optimized-C4-*` or `db-c4a-highmem-*`) or when
  `create_postgres_instance = false`. Off by default because the module's
  own default autoscaler ceilings (main 20 + worker 10 + webhook 50 = 80
  pods) at the default `db_postgresdb_pool_size = 10` already request 800
  connections, far over `db-g1-small`'s default `max_connections` of 50.
  Enable it once you have settled on replica ceilings and a
  `postgres_machine_type` to catch a later regression. It is an optimistic,
  advisory threshold and never fails the plan: it does not subtract reserved
  superuser slots, other clients, or extra pods during a rolling update. Fix
  a warning with one of: lower `db_postgresdb_pool_size`; lower the replica
  ceilings the check counts (the main/worker/webhook-processor autoscaler
  maxima, the fixed replica count of any role whose autoscaler is disabled,
  `n8n_worker_keda_paused_replica_count` while paused, or any
  `n8n_worker_pools` `max_replicas`); or move to a larger
  `postgres_machine_type`. The model assumes n8n connects directly to Cloud
  SQL, so leave the check off behind a connection pooler such as PgBouncer. A cheaper
  single-main sandbox profile built from existing inputs that fits under 50
  connections, and recommends enabling this check, is documented in the new
  [`docs/sandbox.md`](./docs/sandbox.md).
- Optional GKE application-layer secrets encryption (etcd) with a Cloud KMS
  key (`create_gke_kms_key`, `existing_gke_kms_key_id`), following the same
  create-or-reference contract and shared key ring as Cloud SQL, Memorystore,
  and GCS (`create_kms_key_ring`/`existing_kms_key_ring_id`). The module
  grants the GKE service agent `roles/cloudkms.cryptoKeyEncrypterDecrypter`
  on a module-created key only. Gated on `create_gke = true`. Enabling it on
  an existing cluster restarts the control plane while GKE re-encrypts every
  Secret. Clearing both inputs later does not decrypt the cluster; see
  [Turning GKE secrets encryption off](./docs/destroy-cleanup.md#turning-gke-secrets-encryption-off).
  The new `gke_kms_key_id` output reports the key the module configures.
- Optional GKE Secret Manager CSI driver add-on
  (`gke_secret_manager_addon_enabled`), letting pods mount Google Secret
  Manager secrets as files through a caller-owned `SecretProviderClass`. The
  add-on does not sync secrets into Kubernetes Secrets, so it does not
  populate the Secrets the `*_secret_ref` inputs read. The module grants no
  Secret Manager IAM for it. Setting the input back to `false` disables the
  add-on. The module now always sets the add-on state, so on a
  module-managed cluster where someone enabled the add-on outside Terraform,
  the next plan disables it unless you set this input to `true`. Gated on
  `create_gke = true`.
- Two independently opt-in GKE network/identity hardening inputs, both
  defaulting to the module's current behavior so an existing caller sees no
  plan diff. Both take effect only when `create_gke = true`; otherwise they
  are ignored with a warning (a malformed `gke_security_group` still fails
  validation).
  - `gke_enable_private_endpoint` removes the public GKE control-plane
    endpoint. It is validated to require `gke_enable_private_nodes = true`
    and a non-empty `gke_control_plane_authorized_networks` restricted to
    internal RFC 1918 CIDRs. It updates the cluster in place; see
    [Switching an existing deployment to the private endpoint](./docs/post-deployment.md#switching-an-existing-deployment-to-the-private-endpoint).
    In this mode the `kubectl_config_command` output adds `--internal-ip`.
  - `gke_security_group` opts into GKE's Google Groups RBAC feature
    (`authenticator_groups_config.security_group`), validated as
    `gke-security-groups@<domain>`. Enabling it is one-way: setting it back
    to `null` does not disable the feature on the cluster.
- `postgres_password_write_only`, `postgres_password_wo`, and
  `postgres_password_wo_version` let the module-managed Cloud SQL
  PostgreSQL user (`create_postgres_instance = true`) accept its password
  through `google_sql_user.n8n`'s write-only `password_wo` argument instead
  of a `random_password` resource whose result Terraform stores in plain
  text in state. `postgres_password_wo` is an `ephemeral` module variable,
  so this module never writes the value to a plan or state file. That holds
  end to end only if your root module passes an ephemeral value too (an
  ephemeral input variable or an ephemeral resource); an ordinary root
  variable is saved in your plan file, and an ordinary data source stores
  the secret in your state. Empty or whitespace-only values are rejected.
  This mode requires `n8n_database_password_secret_ref`, under a name other
  than the module-managed `n8n-enterprise-db-secret` (the module cannot copy
  a write-only value into the Kubernetes Secret it would otherwise manage),
  makes the `n8n_database_password` output `null`, and is fully opt-in: the
  default (`postgres_password_write_only = false`) behavior is unchanged.
  The first plan after upgrading shows one in-place update to
  `google_sql_user.n8n` with no visible attribute changes, because Terraform
  records the new `password_wo` argument as sensitive even when it is
  `null`; the apply makes no Cloud SQL API call and the next plan is clean.
  `n8n_database_password_secret_ref` now also rejects an empty or
  whitespace-only `name` on every path; such a reference never worked,
  because the module passes the name straight to the chart.
  See [`docs/upgrading-n8n.md`](./docs/upgrading-n8n.md) for the full
  contract, including rotation (Ports
  [n8n-io/terraform-azurerm-n8n#45](https://github.com/n8n-io/terraform-azurerm-n8n/pull/45)).

- `n8n_license_cert_secret_ref` supports offline license activation
  (`N8N_LICENSE_CERT`) for air-gapped or egress-restricted clusters that
  cannot reach n8n's license server. It is mutually exclusive with
  `n8n_license_key` and `n8n_license_key_secret_ref` - exactly one of the
  three must be set. The certificate renders through the shared
  `config.extraEnv` list as a `secretKeyRef`, not through the chart's
  `license.existingSecret` block, which only ever maps to
  `N8N_LICENSE_ACTIVATION_KEY`; `existingSecret` is omitted on this path.
  `license.enabled` stays `true` on this path because the chart also gates
  `N8N_MULTI_MAIN_SETUP_ENABLED` on `license.enabled`, not on which
  credential backs it. `name` and `key` are validated as a Kubernetes Secret
  name (DNS-1123 subdomain) and data key respectively, not just checked for
  non-blank. While the input is set, `n8n_extra_env`,
  `n8n_worker_extra_env`, and `n8n_worker_pools[*].extra_env` reject
  `N8N_LICENSE_CERT`; while it is null they accept it as before, so no
  existing configuration is rejected. `examples/small` passes the input
  through, treating its empty `n8n_license_key` default as unset on this
  path. See ["Offline license
  activation"](./README.md#offline-license-activation), which also covers
  matching the certificate to the instance ID and switching back to a key.
  The certificate covers initial activation only: a fully offline deployment
  should set `N8N_LICENSE_AUTO_RENEW_ENABLED=false` through `n8n_extra_env`,
  block egress to n8n's license server, and request a replacement
  certificate before the current one expires (see ["Offline license
  activation"](./docs/post-deployment.md#offline-license-activation) in
  `docs/post-deployment.md`). Same design as
  [terraform-aws-n8n#171](https://github.com/n8n-io/terraform-aws-n8n/pull/171)
  and
  [terraform-azurerm-n8n#51](https://github.com/n8n-io/terraform-azurerm-n8n/pull/51).

### Changed

- **Provider floor raised (breaking):** `hashicorp/google` and
  `hashicorp/google-beta` now require `~> 8.0` (was `~> 6.0` in 0.1.0). The
  module still needs two features from 6.x: `google_sql_user`'s
  `password_wo`/`password_wo_version` (`postgres_password_write_only`, from
  6.23.0) and `google_container_cluster.secret_manager_config` (from 6.1).
  Both exist in 8.x. `google-beta` uses neither; it moves because the module
  keeps it in lockstep with `google` (`docs/versioning.md`). The examples
  that call the root module declare `~> 8.0` too;
  `modules/controllers/examples/direct-use` stays on `~> 6.0` because the
  controllers submodule needs neither feature. This is a minor-version change
  under the module's stability contract. The provider major was checked
  against the 7.0 and 8.0 upgrade guides: their entries for resources this
  module creates (`google_compute_router`, `google_compute_subnetwork`,
  `google_sql_user`, `google_storage_bucket`, `google_container_cluster`,
  `google_container_node_pool`) need no configuration change. See
  `docs/upgrading-n8n.md`, "Google provider floor raised to ~> 8.0", for
  what to expect on the first plan.
  Rollback: back up your state, in encrypted storage, before 8.x first
  writes it. Any apply on 8.x writes state, even one that plans no changes.
  Provider 8.x writes some resources (for example `google_storage_bucket`)
  at a newer state schema version that 6.x cannot read, so after that,
  reverting the provider constraint alone does not roll
  back.
  Known warning: from provider 8.9.0, `google_container_cluster`'s
  `remove_default_node_pool` is deprecated, so `terraform validate` and
  `terraform plan` print a deprecation warning. The argument still works; the
  suggested replacement needs GKE 1.36.4-gke.1469000 or later.
  Upgrade note: if your dependency lock file selects a 6.x release, run
  `terraform init -upgrade` before planning. If your root module pins either
  provider below 8.0, widen the constraint first. `terraform init -upgrade`
  can also move other providers in your root module, so review the lock
  file diff and the plan before you apply. If you set
  `psa_connection_abandon_on_destroy = false`, the first plan may show a
  one-time in-place update of `google_service_networking_connection.psa` to
  `deletion_policy = "DELETE"`; see `docs/upgrading-n8n.md`.
- `private_cluster_config.enable_private_nodes` itself is no longer
  `ForceNew` under provider 8.x. The module derives the `ForceNew`
  `master_ipv4_cidr_block` from `gke_enable_private_nodes` (`gke.tf`), so
  turning private nodes on plans a cluster replacement when the configured
  control-plane CIDR differs from the value in state. Turning them off sets
  that field to `null`, which keeps the stored value because the field is
  also `Computed`, so it is expected to plan as an in-place update. Neither
  direction was verified against a real cluster. `docs/build-time-decisions.md`'s
  row now describes both directions.
- Default `n8n_chart_version` bumped to `1.14.0` (was `1.13.0`; n8n-hosting
  v1.14.0, 2026-09-30, which bundles n8n `2.41.4` as its `appVersion`, so a
  caller with `n8n_image_tag = null` moves from n8n `2.40.5` to `2.41.4`; n8n
  2.41.x lists no breaking changes). No replica, KEDA, or task-runner template
  changes (`deployment-*.yaml` untouched), so the worker-only task-runner
  capacity rule (`local.n8n_chart_has_worker_only_runners`) now also covers
  `1.14.0`. Upstream changes that reach this module:
  - The chart no longer renders `N8N_AVAILABLE_BINARY_DATA_MODES`
    (n8n-hosting#185; n8n deprecated it and logs a warning whenever it is
    set) and dropped `s3.storage.availableModes` from its schema. The module
    stops sending `availableModes`, so on chart `1.14.0` the deprecated
    variable is not set on any pod and its warning is gone. **The module now
    requires n8n 2.0 or newer.** n8n 2.x ignores the variable, but n8n 1.x
    reads it and defaults to `filesystem` only, so a 1.x image on chart
    `1.14.0` would silently store binary data on each pod's own disk instead
    of GCS. Upgrade a 1.x pin to 2.x before taking this release. A chart
    pinned below `1.14.0` still renders the variable from its own default
    (`"filesystem"`), which n8n 2.x ignores.
  - The module no longer sends the deprecated `WEBHOOK_URL` to images that
    are provably n8n `2.30.0` or newer (the first release that reads
    `N8N_WEBHOOK_URL` and the first that warns about `WEBHOOK_URL` on every
    start). `N8N_WEBHOOK_URL` carries the same value. Older images build
    webhook URLs from `WEBHOOK_URL` only and fall back to
    `http://<n8n_fqdn>:5678/` without it, so the module keeps sending both
    names unless the tags prove the image is current: a versioned
    `n8n_image_tag` (or, for a custom image whose tag is not a version and
    with task runners enabled, `n8n_task_runner_image_tag`) of `2.30.0` or
    newer, or a null tag on the default chart repository at chart `1.12.0`
    or newer (`local.n8n_needs_legacy_webhook_url_env`). A tag only counts
    as versioned with a full numeric `MAJOR.MINOR.PATCH` prefix, so a custom
    tag such as `2.30.mypackages` proves nothing. Floating tags
    (`stable`, `latest`), a null tag on a private chart mirror, and a
    custom image whose tags carry no version still get `WEBHOOK_URL`. Every
    n8n pod rolls once on apply because the env list changes. Ported from
    terraform-aws-n8n#160.
  - `n8n_extra_env`, `n8n_worker_extra_env`, and
    `n8n_worker_pools[*].extra_env` now reject both
    `N8N_AVAILABLE_BINARY_DATA_MODES` and `WEBHOOK_URL` through a dedicated
    deprecated-variable rule (`local.n8n_deprecated_env_names`) instead of
    the module-managed list, so the error says to remove the entry. Both
    names were already rejected, so no previously accepted configuration is
    rejected now; only the message changes.
  - The chart's ConfigMap now emits `N8N_WEBHOOK_URL` instead of
    `WEBHOOK_URL` (n8n-hosting#184, missing from the upstream release
    notes). No effect here: the chart only emits it from its own
    `webhook.url` or `ingress` values, and the module sets neither.
    `tests/scripts/check-n8n-chart.sh` now fails if the chart renders the
    legacy `WEBHOOK_URL` itself, or renders
    `N8N_AVAILABLE_BINARY_DATA_MODES` (after confirming the S3 env block
    rendered, so the check cannot pass vacuously).
  - The chart's own values validation now reports every failure in one
    render instead of stopping at the first (n8n-hosting#209).
  - See `docs/upgrading-n8n.md`, "Moving from chart 1.13.0 to 1.14.0".
- Default `keda_chart_version` bumped to `2.21.0` (was `2.20.1`; KEDA
  v2.21.0), in the root module and `modules/controllers`. This is a security
  fix (see Security below). KEDA 2.21 lists three breaking changes
  (service-account-token audience enforcement for Vault and
  `boundServiceAccountToken` authentication, Azure Pipelines in-flight jobs,
  removed Temporal scaler settings); none applies to the module, whose
  `TriggerAuthentication` uses only `secretTargetRef` and which uses neither
  scaler. With `install_keda = true` (the default), a caller that does not
  pin `keda_chart_version` gets an in-place Helm upgrade on the next apply,
  and the KEDA operator pods roll once; nothing in the n8n namespace is
  replaced. The move also picks up KEDA 2.20.2, which reports HPA health in
  a new `HPAActive` `ScaledObject` condition instead of `Ready`;
  `tests/scripts/smoke-test.sh` now reads it too. KEDA 2.21 is tested on
  Kubernetes v1.34 to v1.36 (2.20: v1.33 to v1.35). On 2026-10-13 that
  covered every version GKE's `REGULAR` and `STABLE` channels offered; GKE's
  release schedule (checked 2026-10-29) lists 1.37 on `RAPID` since
  2026-09-02 and on `REGULAR` since 2026-10-22, so check your cluster's
  version. Verified live on `examples/small` (GKE 1.36.4, `REGULAR`): the
  in-place upgrade from `2.20.1` planned only the KEDA release change; after
  apply the `ScaledObject` stayed `Ready=True` and `HPAActive=True`, the smoke
  test with `LOAD_TEST=true` passed with Redis AUTH both off and on (turning
  AUTH on for an existing instance needed a second apply, a separate bug fixed
  in #54), the re-plan was clean, and a rollback to `2.20.1` was also a clean
  in-place update. See `docs/upgrading-n8n.md`, "Moving from KEDA chart 2.20.1 to
  2.21.0".
- Default `n8n_chart_version` bumped to `1.15.0` (was `1.14.0`; n8n-hosting
  v1.15.0, which bundles n8n `2.42.4` as its `appVersion`, so a caller with
  `n8n_image_tag = null` moves from n8n `2.41.4` to `2.42.4`; the n8n release
  notes for 2.42.0 through 2.42.4 list no breaking changes). No replica, KEDA,
  or task-runner template changes (`deployment-*.yaml` untouched), so the
  worker-only task-runner capacity rule (`local.n8n_chart_has_worker_only_runners`)
  now also covers `1.15.0`. Upstream changes that reach this module:
  - The chart now renders `DB_POSTGRESDB_SSL_ENABLED` from
    `database.ssl.enabled` instead of `DB_POSTGRESDB_SSL`, which n8n does not
    read (n8n-hosting#175). The module sets `database.ssl.enabled` only for
    `db_postgresdb_ssl_ca_pem` with `db_postgresdb_ssl_reject_unauthorized = true`;
    there, on the upstream repository at a released chart `1.15.0` or newer,
    it now omits its own `DB_POSTGRESDB_SSL_ENABLED` extraEnv entry, so the
    variable appears once per pod instead of twice. Without a CA the behavior
    is unchanged, and older charts, prerelease chart versions (e.g.
    `1.15.0-rc.1`), and custom chart repositories keep the module's entry;
    build metadata (e.g. `1.15.0+build.5`) still counts as the release.
  - New chart values `extraObjects` and `database.ssl.existingSecret`
    (n8n-hosting#219, #222); the module sets neither.
  - See `docs/upgrading-n8n.md`, "Moving from chart 1.14.0 to 1.15.0".
- Default `n8n_chart_version` bumped to `1.16.0` (was `1.15.0`; n8n-hosting
  v1.16.0, which bundles n8n `2.43.5` as its `appVersion`, so a caller with
  `n8n_image_tag = null` moves from n8n `2.42.4` to `2.43.5`; the n8n release
  notes for 2.43.0 through 2.43.5 list no breaking changes). Upstream changes
  that reach this module:
  - `templates/deployment-main.yaml` and `templates/deployment-worker.yaml`
    changed (shared helpers for pod/container `securityContext` and the
    task-runner sidecar), but the worker-only task-runner capacity rule
    (`local.n8n_chart_has_worker_only_runners`) still applies: the sidecar's
    standalone-mode gate (`n8n.mainTaskRunnersEnabled`, n8n-hosting#179) is
    byte-for-byte unchanged, so `1.16.0` is added to that list.
  - **Multi-main guard, already satisfied.** The chart now refuses to render
    `replicaCount > 1` or `hpa.main.maxReplicas > 1` without
    `multiMain.enabled = true`, and refuses `multiMain.enabled = true`
    without `license.enabled = true` (n8n-hosting#229). The module already
    always sets `multiMain.enabled` from the same effective main-replica
    count it sets `replicaCount`/`hpa.main.maxReplicas` from, and always sets
    `license.enabled = true`, so no module change was needed; a negative
    render fixture in `tests/scripts/check-n8n-chart.sh` now proves the
    guard trips on the combinations the module never produces.
  - **The main `PodDisruptionBudget` no longer renders at one main
    replica.** Previously the chart rendered a permissive PDB
    (`minAvailable: 0`) for a single main; now it renders no PDB object at
    all unless main exceeds one replica, by `replicaCount`/
    `multiMain.replicas` or `hpa.main.minReplicas` (n8n-hosting#228). The
    module's own values are unchanged (`pdb.enabled = true`,
    `local.n8n_main_pdb_min_available`), so this only changes what the
    chart does with them: a single-main deployment now has no `n8n-main`
    PDB object to query at all, rather than one with `minAvailable: 0`.
    `tests/scripts/check-n8n-chart.sh` now asserts the PDB's absence
    instead of its `minAvailable` value in that topology (it always
    renders the one pinned chart). `tests/scripts/smoke-test.sh` checks a
    live, possibly caller-overridden deployment, so it reads the chart
    version actually deployed (the `helm.sh/chart` label on the main
    Deployment) and asserts absence only on `1.16.0` or newer, falling
    back to the old `minAvailable: 0` assertion on an older pin. If the
    label cannot be parsed, it accepts either shape and still fails on a
    more restrictive budget.
  - **Task-runner sidecar liveness probe**, enabled by default
    (`taskRunners.probes.liveness`, port 5680, path `/healthz`). The module
    sets neither `taskRunners.probes` nor
    `N8N_RUNNERS_LAUNCHER_HEALTH_CHECK_PORT`, so the chart's default applies
    unmodified; the task-runner fixture in `check-n8n-chart.sh` now also
    asserts the probe renders on the worker sidecar.
  - New values the module does not set: `editor.url` (would collide with
    the module's own `N8N_EDITOR_BASE_URL` extraEnv entry if ever set,
    n8n-hosting#243), `podSecurityContext`/`containerSecurityContext`
    per-role overrides (n8n-hosting#236), `hostAliases` (n8n-hosting#167),
    `image.digest`/`taskRunners.image.digest` (n8n-hosting#240), and
    `persistence.annotations` (n8n-hosting#240). The chart's own
    `editor.url`/`ingress.enabled`/`webhook.url` all stay unset by this
    module, so its `N8N_EDITOR_BASE_URL` ConfigMap entry stays empty and
    does not duplicate the module's own extraEnv entry.
  - See `docs/upgrading-n8n.md`, "Moving from chart 1.15.0 to 1.16.0".
- **Changed default:** `redis_maxmemory_policy` (default `"noeviction"`) now
  sets `redis_configs["maxmemory-policy"]` on the module-managed Memorystore
  instance, replacing Memorystore's own `volatile-lru` default. Under memory
  pressure, `volatile-lru` evicts keys that carry a TTL. These include Bull's
  per-job lock keys, so an in-flight n8n execution can lose its lock and fail
  as stalled. `noeviction` instead rejects writes once the instance is full.
  This is an in-place configuration update with no instance restart, but it
  overwrites any `maxmemory-policy` set outside Terraform; see
  [`docs/upgrading-n8n.md`](./docs/upgrading-n8n.md#memorystore-maxmemory-policy-now-defaults-to-noeviction).
- **Breaking:** `required_version` is now `>= 1.13` (was `>= 1.9`).
  The `ephemeral` variable `postgres_password_wo` needs Terraform 1.10, and
  passing it to the write-only `password_wo` argument needs 1.11 (see
  "Added" above). 1.13 is the floor because `terraform test` on 1.12 and
  older leaves about one provider process running per `run` block until the
  command exits (n8n-io/terraform-google-n8n#30), which 1.13.0 does not. CI
  now runs on Terraform 1.16.6 and also runs every `terraform test` suite
  on 1.13.0, so the floor stays tested. The floor applies module-wide regardless of
  whether you set that variable, because Terraform parses `ephemeral` and
  write-only syntax from this module's HCL unconditionally. The
  `modules/controllers` submodule keeps `>= 1.9`. Upgrade the Terraform CLI,
  and run `terraform init -upgrade` for the provider floor above, before
  applying; see
  [`docs/upgrading-n8n.md`](./docs/upgrading-n8n.md#terraform-cli-floor-raised-to--113)
  (Ports
  [n8n-io/terraform-azurerm-n8n#45](https://github.com/n8n-io/terraform-azurerm-n8n/pull/45)).

### Fixed

- `check.gke_capacity_cpu_fits_requested_replicas` and
  `check.gke_capacity_memory_fits_requested_replicas` now count
  `n8n_worker_keda_paused_replica_count` while `n8n_worker_keda_pause` is true
  (and the module manages the worker `ScaledObject`), via the shared
  `local.capacity_worker_modeled_max_replicas` that the PostgreSQL
  connection-budget check also uses. A paused count above
  `n8n_worker_keda_max_replicas` no longer hides an over-capacity node pool.
  Both warnings suggest lowering `n8n_worker_keda_paused_replica_count` only
  while that count is above the worker maximum. Advisory checks only; plan
  and apply are unaffected.
- `tests/scripts/check-checkov.sh` (contributor tooling, no module change)
  now removes every exported `TF_VAR_*` variable, including names with
  hyphens, before it runs checkov. On checkov 3.3.20 an exported `TF_VAR_*`
  can make checkov ignore `--var-file`, so the opt-in pass would stop
  applying `tests/checkov/opt-in.tfvars` (seen in terraform-aws-n8n#199).
  CI exports none, so its results do not change.
- `tests/scripts/check-version-drift.sh` (contributor tooling, no module
  change) now evaluates each provider constraint against the latest
  registry release instead of looking for the version number in the
  constraint text. A constraint that already accepts the latest release
  (`~> 3.0` against 3.3.0) reports `OK` instead of `DRIFT`; only a release
  outside the constraint reports `DRIFT`. A constraint the evaluator cannot
  parse (for example a prerelease constraint) reports an explicit `ERROR`.
  Prerelease registry releases are still skipped before evaluation, as
  before, so they never count as the latest release. The evaluator
  lives in `tests/scripts/lib/constraints.sh`, and the offline test
  `tests/scripts/test-version-drift-constraints.sh` runs in CI with the
  other `tests/scripts/test-*.sh` scripts.
- `examples/split-ingress`: the three exposure-specific Services now request
  `cloud.google.com/neg` explicitly and ignore the controller-written
  `cloud.google.com/neg-status`. Before, any re-apply removed the annotations
  GKE had added, and both Ingresses stopped syncing with `service is type
  ClusterIP, expected NodePort or LoadBalancer`. A plan-time test now checks
  the annotation, and `docs/ingress-options.md` notes that Services copied
  for a GKE Gateway must leave out these Ingress-only annotations.
- Turning `redis_auth_enabled` on for an existing module-managed Memorystore
  instance now works in a single apply. Before, the first apply turned AUTH on
  and then failed with "Provider produced inconsistent final plan" on
  `kubernetes_secret.redis_auth`. The google provider plans `auth_string` as
  its old empty value during the in-place update, so the Secret was planned
  with an empty password. The Secret, the KEDA `TriggerAuthentication`, and
  the n8n Helm update were left unapplied. Until a second apply, KEDA could
  not read the queue (`NOAUTH Authentication required`), so workers stopped
  autoscaling. A new `terraform_data.redis_auth_gate`, created on the apply
  that turns AUTH on, now keeps the Secret's password "known after apply"
  until Memorystore returns the real string. Deployments that already run with
  AUTH on see a one-time in-place update of `kubernetes_secret.redis_auth`
  when they first apply this version. The stored password does not change.
- Module-created Cloud KMS keys for Cloud SQL, Memorystore, and GCS
  (`google_kms_crypto_key.postgres`, `.redis`, and `.gcs`) now carry the
  module's standard labels (`local.gcp_labels`, including `common_labels`),
  like the GKE secrets-encryption key (`google_kms_crypto_key.gke`) already
  does. Applying this is an in-place label update on existing keys: no key
  replacement and no re-encryption. The provider manages only the label keys
  in the configuration, so labels added outside Terraform under other keys
  are kept, but a label added outside Terraform under the same key as a
  module label (`managed_by`, `app`, `cluster`, or a `common_labels` key) is
  overwritten. Keys supplied through `existing_*_kms_key_id` are not
  touched.
- `friendly_name_prefix` now rejects values containing `google` at plan time
  when `create_gcs_bucket = true`. The module builds its GCS bucket names from
  the prefix and Cloud Storage refuses any bucket name containing `google`,
  which previously failed mid-apply after most of the stack was created. With
  `create_gcs_bucket = false` no bucket name is built from the prefix, so
  existing deployments that use `existing_gcs_bucket_name` are unaffected.
- `db_postgresdb_ssl_ca_pem` now rejects bundles over 131,050 bytes in UTF-8
  after trimming (CRLF line endings count as two bytes per line break). The
  module counts bytes, not characters, because Terraform's `length()` counts a
  multibyte character or a CRLF line break once. n8n receives the bundle as
  the single environment variable `DB_POSTGRESDB_SSL_CA`, and Linux cannot
  start a container whose single environment string exceeds 131,072 bytes
  (with 4 KiB pages), so an oversized bundle previously passed the plan and
  then failed every main, worker, and webhook-processor container with
  `argument list too long`.
- The module-created load balancer static IP
  (`google_compute_global_address.lb`) and Private Services Access range
  (`google_compute_global_address.psa`) now carry the module's standard
  labels (`local.gcp_labels`, including `common_labels`). Terraform plans this
  as an in-place label update on each address (`labels` does not force
  replacement). This was verified live on an existing `examples/small`
  deployment with Cloud SQL and Memorystore using the PSA range: the plan
  showed only the label updates on the two addresses, with no replacement of
  either address, the network, `google_service_networking_connection.psa`,
  Cloud SQL, or Memorystore. The apply succeeded, the static IP did not
  change, and n8n kept serving traffic. Reverting the change removed the
  labels in place the same way. The provider manages only the
  label keys in the configuration, so labels added outside Terraform under
  other keys are kept. A label under the same key as a module label
  (`managed_by`, `app`, `cluster`, or a `common_labels` key) is overwritten,
  whether it was added outside Terraform or through the provider's
  `default_labels`. After reverting this change and applying, keys still set
  in the provider's `default_labels` take those values again and the other
  module label keys are removed. Overwritten values that were set outside
  Terraform are not restored. The update calls the Compute Engine
  `globalAddresses.setLabels` API, so the deploying identity needs
  `compute.globalAddresses.setLabels` in the project that owns each address.
  For the PSA range on a Shared VPC (`existing_network_project_id` set), that
  is the host project.
- The prerequisite API lists in the README, the example READMEs, and
  `scripts/preflight.sh` now include `cloudresourcemanager.googleapis.com`.
  The module always reads the project (`data.google_project.n8n`) and the
  Service Networking connection looks the project up through it, so `apply`
  failed with `Cloud Resource Manager API has not been used in project ...`
  in a project that had never enabled it. They also include
  `storage.googleapis.com`, because the module always creates a bucket IAM
  binding and, by default, the GCS buckets and HMAC key.
- The README now names the project roles a deploying identity needs beyond
  `roles/editor`, each qualified by the switch that creates the resource it
  authorizes: `roles/servicenetworking.networksAdmin` (Service Networking
  peering, `create_psa = true`), `roles/iam.serviceAccountAdmin` (the
  Workload Identity binding, always), `roles/resourcemanager.projectIamAdmin`
  (the module's project IAM bindings, `create_gke` or
  `create_postgres_instance`), and `roles/container.admin` (the KEDA
  release's cluster-scoped RBAC, `install_keda`). Each missing role failed a
  live apply of `examples/small` (defaults). `scripts/preflight.sh` now also
  checks `container.clusterRoles.create`, `container.clusterRoleBindings.create`,
  `container.roles.create`, and `container.roleBindings.create`, gated on a new
  `CHECK_KEDA_RBAC` toggle (default true, following `CHECK_CLOUD_DNS`'s pattern)
  so it does not reject `install_keda = false` deployments. The README also
  notes that `storage.buckets.setIamPolicy` on the n8n bucket is always
  needed (`roles/editor` usually covers it on a bucket the module creates,
  but not on an existing bucket), that Kubernetes RBAC can replace
  `roles/container.admin` on an existing cluster, and that the preflight
  script checks only a core set of permissions and does not read the
  `create_*` switches, so it can pass while `apply` still fails, or report
  missing permissions on customer-managed paths that `apply` does not need.
  The README no longer lists `certificatemanager.googleapis.com` for
  `tls_mode = "google_managed"`: the module uses a GKE `ManagedCertificate`,
  not Certificate Manager. The API lists now also name the conditional
  `dns` API (`cloud_dns_zone_name` set with `create_ingress = true`) and `orgpolicy` API
  (`manage_sa_key_org_policy = true`) where the example exposes them.
- `scripts/preflight.sh` reported the `iam.disableServiceAccountKeyCreation`
  org policy as unreadable whenever `orgpolicy.googleapis.com` was enabled,
  because `gcloud` prints the effective enforce value as `True`/`False` and
  the script only matched `TRUE`/`FALSE`. A non-enforced policy now reports
  `[ok]`, and an enforced one reports `[BLOCK]` instead of a warning. An
  enforced policy now always sets the warning flag, even when the identity
  holds `orgpolicy.policy.set`, so an otherwise passing run reports
  `PASS with warnings`. With the default `manage_sa_key_org_policy = false`
  and a module-created HMAC key, `apply` fails until the policy is relaxed.

### Security

- The new `keda_chart_version` default, `2.21.0` (see Changed above), is the
  first KEDA release with the fix for the critical CVE-2026-77524
  ([GHSA-637c-6jxx-4rwm](https://github.com/advisories/GHSA-637c-6jxx-4rwm)):
  a namespace admin could escalate to cluster admin through a
  `TriggerAuthentication`. Every earlier KEDA release, including the old
  `2.20.1` default, is affected, whether or not the module's own
  `TriggerAuthentication` uses the affected authentication modes. Callers who
  pin an older `keda_chart_version`, or who manage KEDA themselves with
  `install_keda = false`, must move to `2.21.0` or later to get the fix.

## [0.1.0] - 2026-09-29

Initial release. Nothing was tagged before this version. The pre-release
development history, including every intermediate rename and breaking change
made on `main`, is preserved in the
[pre-release `CHANGELOG.md`](https://github.com/n8n-io/terraform-google-n8n/blob/2a364954f8323942fa67874a3a1e67f4e6f2d90d/CHANGELOG.md).

### Added

- Production-grade, multi-main n8n Enterprise deployment in queue mode on
  Google Kubernetes Engine (GKE): dedicated main, worker, and webhook-processor
  pods, fronted by a native GKE Ingress (Google Cloud L7 load balancer).
  Requires an n8n Enterprise license for multi-main.
- **Explicit, per-layer ownership model.** Network/PSA, GKE, Cloud SQL,
  Memorystore Redis, the GCS bucket, the Kubernetes namespace, and ingress
  each have a `create_*` switch, and every autoscaler (HPA/KEDA) has its own
  `*_enabled` switch, so the module can own a layer end-to-end or attach to a
  caller-managed equivalent independently per layer. See
  [`docs/customer-managed-infrastructure.md`](./docs/customer-managed-infrastructure.md)
  for the full ownership/security-boundary matrix.
- 11 runnable example roots: `small`, `medium`, `large` (sizing tiers),
  `cloudflare` and `godaddy` (DNS-provider variants), `split-ingress`
  (public/private route isolation), `customer-managed-cluster`,
  `customer-managed-redis`, `customer-managed-gcs`, and
  `customer-managed-everything` (ownership-boundary variants), and
  `worker-pools` (**EARLY ALPHA, SUBJECT TO CHANGE WITHOUT NOTICE**, tracks
  an unreleased upstream n8n/chart preview feature).
- Regional, VPC-native GKE cluster with a managed, autoscaled node pool, a
  dedicated least-privilege node service account, GKE Dataplane V2, Shielded
  nodes, and Workload Identity so pods authenticate to Google Cloud APIs
  without static keys. `create_gke = false` attaches to an existing cluster
  instead.
- Public `modules/controllers` submodule: the KEDA Helm release and an
  optional pd-balanced `StorageClass` behind a typed, validated contract,
  independently consumable (see `modules/controllers/examples/direct-use`).
- Cloud SQL for PostgreSQL over Private Service Access, with restore/clone
  support, configurable backup and transaction-log retention, optional query
  logging, and an explicit Cloud KMS create-or-reference CMEK key. External
  PostgreSQL is supported via `create_postgres_instance = false`.
- Memorystore for Redis over Private Service Access, with optional AUTH, TLS
  in transit (trusted end-to-end by n8n and KEDA), opt-in RDB persistence, an
  opt-in private Redis-metrics exporter, and its own CMEK key. External
  Redis-compatible services are supported via `create_redis_instance = false`.
- Google Cloud Storage bucket for n8n binary data, reached through the
  S3-compatible driver via an HMAC key, with CMEK, public-access prevention, a
  noncurrent-version lifecycle rule, and a dedicated access-log bucket. A
  bring-your-own bucket is supported via `create_gcs_bucket = false`; HMAC
  identity ownership is a separate, independent switch and works with either
  a module-managed or a bring-your-own bucket.
- KEDA-based worker autoscaling on Redis/Bull queue depth, including
  per-pool scaling for the EARLY ALPHA `n8n_worker_pools` feature, plus an
  HPA for main and webhook-processor pods. `n8n_worker_keda_pause` and
  `n8n_worker_keda_paused_replica_count` pause autoscaling of the default
  worker Deployment only; worker pools keep scaling.
- Google Secret Manager access for n8n's own External Secrets feature, scoped
  to a caller-declared secret allow-list.
- TLS via `tls_mode`: `google_managed` (default, `ManagedCertificate`),
  `secret` (existing Kubernetes TLS secret, e.g. cert-manager), `custom`
  (bring-your-own PEM), and `self_signed`; optional Cloud DNS A-record
  management or bring-your-own DNS; multi-hostname coverage via
  `n8n_additional_domains`; an optional module-managed Cloud Armor security
  policy (including the Log4Shell/CVE-2021-44228 canary rule) or an existing
  policy reference; and an optional ingress SSL policy.
- A wide n8n runtime-configuration surface: custom n8n/task-runner images and
  pull secrets, extra volumes/env, a credentials-overwrite Secret reference, a
  custom task-runner launcher-config ConfigMap reference, community-package
  registry/security controls, pod-level DNS config, graceful-shutdown timeout,
  execution-data storage mode (`database` or `s3`), and license delivery via a
  direct key or an existing Secret reference.
- A non-blocking managed-GKE capacity guardrail (`capacity.tf`/`checks.tf`)
  that warns, at plan time, when configured replica maxima across main,
  worker, and webhook-processor pods could exceed the node pool's estimated
  allocatable CPU/memory.
- A curated Checkov security baseline: CMEK key rotation, Cloud SQL audit
  logging flags, VPC Flow Logs plus an explicit deny-all-ingress firewall
  rule, and GKE Dataplane V2/Shielded-node/no-client-certificate
  hardening, with CI running Checkov `soft_fail: false` (hard gate) plus a
  second opt-in pass (`tests/checkov/opt-in.tfvars`) that enables the
  default-off Redis exporter, which a default-tfvars scan cannot evaluate.
  The opt-in pass runs with `--skip-path examples` and accepts only exact
  root-module addresses as proof that it evaluated the exporter Deployment
  and Service. Against Checkov `3.3.20`, the default pass reports 111
  passed, 0 failed, and 189 skipped checks, and the opt-in pass reports 0
  failed checks.
- Plan-time `terraform test` suites at the module root, in every example, and
  in `modules/controllers`, using mocked providers so they run offline with no
  Google Cloud credentials, plus a credential-free n8n Helm chart rendering
  regression check (`tests/scripts/check-n8n-chart.sh`).
- A post-apply smoke test (`tests/scripts/smoke-test.sh`) for live
  deployments. It checks the queue-mode topology the module always deploys,
  fails when the `n8n-worker` Deployment is absent, and asserts the
  single-main safeguards when one main replica is selected: a main HPA
  pinned to one replica (or one fixed replica when
  `n8n_main_hpa_enabled = false`), the `Recreate` strategy, and PDB
  `minAvailable = 0`.
- Contributor tooling: `CONTRIBUTORS`, a `.github/CODEOWNERS` header, a
  `Taskfile.yml` that wraps the local check loop (`task ci`) across the
  module root, every example, and `modules/controllers`, and
  `scripts/check-variable-banners.sh` (`task banners`), which verifies every
  `variable` and `output` block sits under its documented `# ── Section ──`
  banner.
- Governance and operations docs: `docs/versioning.md` (every pinned version,
  its bump tier, and a weekly automated drift report), `docs/upgrading-n8n.md`,
  `docs/manual-verification-checklist.md`, `docs/customer-managed-infrastructure.md`,
  `docs/troubleshooting.md`, `docs/destroy-cleanup.md`, `docs/post-deployment.md`,
  `docs/istio-ingress.md`, `docs/helm-chart-coverage.md`, and `ROADMAP.md`.

### Compatibility

- **Terraform CLI:** `>= 1.9`. CI runs the pinned version listed in
  [`docs/versioning.md`](./docs/versioning.md).
- **`google` and `google-beta` providers:** `~> 6.0`.
- **`kubernetes` provider:** `~> 3.0`.
- **`helm` provider:** `~> 3.0`.
- **`kubectl` provider (`gavinbunney/kubectl`):** `~> 1.14`.
- **`tls` provider:** `~> 4.0`. **`random` provider:** `~> 3.0`. **`time`
  provider:** `~> 0.14`.
- **n8n Helm chart:** `1.13.0` default (n8n `2.40.5`). **KEDA Helm chart:**
  `2.20.1` default. See [`docs/versioning.md`](./docs/versioning.md) for the
  complete pin inventory.
- **Validated on:** a recent GKE `REGULAR` release channel version and Cloud
  SQL `POSTGRES_16`.
- **CI toolchain:** Checkov `3.3.20` (`bridgecrewio/checkov-action@v12.3126.0`)
  and TFLint `v0.64.0`.

### Known limitations

- This module is preliminary and not scale-validated (no load test). Expect
  breaking changes in `0.x` minor releases, as described in
  [README.md, Stability & versioning](./README.md#stability--versioning).
- `kubernetes_namespace` and several `kubernetes_secret` resources still use
  the unversioned resource types, so they plan with a cosmetic "Deprecated
  Resource" warning under `kubernetes` provider 3.x. They are not renamed to
  their `_v1` equivalents because the provider has no `moved` support across
  that rename (`hashicorp/terraform-provider-kubernetes` issue #2812), and a
  rename would destroy and recreate the namespace. If your root module
  constrains `kubernetes` to `~> 2.0`, widen it first, or `terraform init`
  cannot satisfy both constraints.
- See [README.md → Out of scope](./README.md#out-of-scope) for what this
  release explicitly does not cover.
- `n8n_worker_pools` is **EARLY ALPHA, SUBJECT TO CHANGE WITHOUT NOTICE**: it
  tracks an n8n feature and a chart preview build that are themselves
  unreleased upstream (see the `worker-pools` example's README).
- [`docs/manual-verification-checklist.md`](./docs/manual-verification-checklist.md)
  lists 15 runtime-only scenarios (topology transitions, credential/config
  rotation restarts, restore/clone key continuity, TLS/DNS alias coverage,
  the Redis command-prefix transition, Memorystore RDB recovery, and license
  entitlement boundaries) that mocked `terraform test` cannot exercise.
  Several were run live against disposable `examples/small` deployments
  (recorded in that document); the rest are tracked there as not yet run.

[Unreleased]: https://github.com/n8n-io/terraform-google-n8n/compare/0.2.0...HEAD
[0.2.0]: https://github.com/n8n-io/terraform-google-n8n/compare/0.1.0...0.2.0
[0.1.0]: https://github.com/n8n-io/terraform-google-n8n/releases/tag/0.1.0

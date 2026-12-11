# n8n Helm chart coverage

Every top-level key in the pinned n8n Helm chart's `values.yaml`
(`n8n_chart_version` default: **2.0.0**, `oci://ghcr.io/n8n-io/n8n-helm-chart/n8n`),
and how this module surfaces it, if at all. Kept honest by
`tests/scripts/check-helm-chart-coverage.sh`, which fails when this file's
declared chart version disagrees with `variables.tf`'s `n8n_chart_version`
default, or when the pinned chart's `values.yaml` has gained a top-level key
this table never mentions.

Chart 2.0 shipped as a tagged stable release,
[`v2.0.0`](https://github.com/n8n-io/n8n-hosting/releases/tag/v2.0.0)
(`n8n_chart_version` default: **2.0.0**). Verified directly against that
tag (`N8N_CHART_DIR` pointed at a `v2.0.0` checkout). Besides
`imagePullSecrets` (below, not used by this module), it folds in: env delivered as per-component maps
via `envFrom` instead of nine `extraEnv`/`extraEnvFrom` lists
(n8n-io/n8n-hosting#250); `editor.url`/`webhook.url` as the chart-native
source of `N8N_EDITOR_BASE_URL`/`N8N_WEBHOOK_URL`, dropping
`secretRefs.env.N8N_HOST`/`N8N_PORT`/`N8N_PROTOCOL` and `webhook.timeout`
(#250); worker liveness/readiness/startup probes moving from an always-true
`pgrep` exec check to the queue health HTTP endpoint (#233, no module
action: the module sets no `probes.worker.*`/`redis.healthCheck.*` value);
workers and webhook processors starting through the image entrypoint instead
of a bare `command: ["n8n"]`, so they now trust
`/opt/custom-certificates` the same way main does (#241, no module action:
the module sets no container `command`); and the chart failing the render on
any values key it retired, naming the replacement (#247, verified against
this module's own rendered values; none hit a retired key). See
`UPGRADING.md` in the chart repo and
[`docs/upgrading-n8n.md`](./upgrading-n8n.md).

| Chart key | Module surface | Notes |
| --- | --- | --- |
| `image` | `n8n_image_repository`, `n8n_image_tag` | |
| `imagePullSecrets` | Not set | New top-level key in chart 2.0 (#180). The module does not use it: `n8n_image_pull_secrets` attaches the secrets to a module-managed ServiceAccount instead (see `serviceAccount`), so an upgrade does not change the pods' ServiceAccount or Workload Identity principal |
| `nameOverride` | Not surfaced | No caller need identified; the module's own naming (`friendly_name_prefix`) already scopes resource names |
| `fullnameOverride` | Not surfaced | Same as `nameOverride` |
| `commonLabels` | Not surfaced directly | The module sets its own label set on the resources it creates; chart-level `commonLabels` would duplicate that without a documented gap |
| `commonAnnotations` | Not surfaced | No caller need identified |
| `queueMode` | `n8n_worker_concurrency` (via `queueMode.workerConcurrency`, default worker Deployment only, not worker pools); `n8n_execution_concurrency_limit` (via `N8N_CONCURRENCY_PRODUCTION_LIMIT` in `env.worker`); worker replica/resource inputs; `n8n_worker_pools` (via `queueMode.workerGroups`) | `queueMode.enabled` is always `true`; this module runs queue mode only. Worker pools are early alpha and require chart support. `executions.concurrency.productionLimit` is a retired chart value (decision 0029); n8n reads a worker's concurrency from the `N8N_CONCURRENCY_PRODUCTION_LIMIT` environment variable instead. The chart fails the render when both `queueMode.workerConcurrency` and that variable set a worker's concurrency, so the module rejects `n8n_worker_concurrency` while `n8n_execution_concurrency_limit` is not `-1`; with the limit at its default `-1`, `n8n_worker_concurrency` is allowed |
| `webhookProcessor` | Webhook replica/resource inputs (`n8n_webhook_*`) | Always enabled |
| `multiMain` | `n8n_main_hpa_min_replicas`/`n8n_main_fixed_replicas` (topology derivation) | Single-main vs multi-main is derived from the effective main replica count, not set directly. Chart `1.16.0` and newer refuse `replicaCount`/`hpa.main.maxReplicas` above 1 without `multiMain.enabled=true`, and refuse `multiMain.enabled=true` without `license.enabled=true` (n8n-hosting#229); the module always keeps these three in lockstep (`multiMain.enabled`, `replicaCount`/`hpa.main.maxReplicas`, and an unconditional `license.enabled=true`), so it can never trip either guard |
| `taskRunners` | `n8n_task_runners_enabled`, `n8n_task_runner_timeout`, `n8n_task_runner_custom_config` | Since chart 1.12.0 the sidecar renders on worker pods only in queue mode (n8n-hosting#179); main and webhook-processor pods carry none |
| `strategy` | Derived (`local.n8n_main_strategy`) | `Recreate` at one main replica (election staging), chart default above one |
| `podLabels` | `google_partner_attribution_label` (only `goog-partner-solution`) | Only set when that input is non-empty; no general pass-through |
| `replicaCount` | Derived (`local.n8n_effective_main_replica_count`) | Always set explicitly, alongside `multiMain.replicas`, so an upstream chart default change cannot silently change single-main replica count unnoticed (set since the 0.4.0 topology work) |
| `service` | `n8n_main_service_annotations`-equivalent wiring (BackendConfig) | |
| `ingress` | Not surfaced (chart-level) | This module disables the chart's own Ingress and manages its own `kubernetes_ingress_v1.n8n` in `n8n.tf`, including the `/mcp` route the chart's Ingress would otherwise add |
| `httpRoute` | Not surfaced | New top-level key in chart 2.0 (Gateway API `HTTPRoute`, an alternative to `ingress`); this module manages its own GKE Ingress resource outside the chart, so it is left disabled |
| `persistence` | Not surfaced | n8n's binary/execution data goes to Cloud SQL/GCS (`n8n_execution_data_storage_mode`), not a chart-managed PVC |
| `homeEmptyDir` | Not surfaced | New top-level key, added to `main` after the `2.0.0` tag (n8n-hosting#316, not in the pinned `v2.0.0`); for pods running under an assigned UID with no writable `/home/node` (e.g. OpenShift's restricted SCC), not a scenario this module's GKE nodes hit |
| `extraVolumes` | `n8n_extra_volumes` (merged with module-managed CA/credential-overwrite mounts) | |
| `extraVolumeMounts` | `n8n_extra_volume_mounts` (merged) | |
| `extraObjects` | Not surfaced | Arbitrary extra Kubernetes objects rendered through the Helm release (chart `1.15.0`, n8n-hosting#219); no caller need identified, and objects the module does not own would sit inside its Helm release lifecycle |
| `extraContainers` | Not surfaced | No sidecar-injection need identified; would need its own security-review contract before exposing |
| `extraInitContainers` | Not surfaced | Same as `extraContainers` |
| `dnsPolicy` | Not surfaced | |
| `dnsConfig` | `n8n_dns_config` | |
| `hostAliases` | Not surfaced | No caller need identified; present since chart 1.16.0 (n8n-hosting#167) |
| `resources` | `n8n_main_*`/`n8n_worker_*`/`n8n_webhook_*` CPU/memory request/limit inputs | |
| `enableServiceLinks` | Not surfaced (chart default retained, `false`) | New top-level key; n8n reads none of the `<SERVICE>_SERVICE_HOST`/`_PORT` variables Kubernetes would otherwise inject, so the chart's own default is kept |
| `nodeSelector` | Not surfaced | No caller need identified; node placement is via the module-managed node pool |
| `tolerations` | Not surfaced | Same as `nodeSelector` |
| `affinity` | Derived (`multiMain.antiAffinity`) only | No general pod affinity/anti-affinity escape hatch |
| `nodePlacement` | Not surfaced | |
| `podSecurityContext` | Not surfaced (chart default retained) | Nested `shared`/`main`/`worker`/`webhookProcessor` maps (chart 1.16.0 added the per-role split, n8n-hosting#236; chart 2.0 kept it, dropping the old top-level `securityContext` alias). None set, so the chart's own `shared` default pod security context applies to every role |
| `containerSecurityContext` | Not surfaced (chart default retained) | Nested `shared`/`main`/`worker`/`webhookProcessor`/`taskRunner` maps (chart 1.16.0 added the per-container split, n8n-hosting#236; chart 2.0 kept it, dropping the old top-level `securityContext` alias). None set, so the chart's own hardened `shared` default (no privilege escalation, all capabilities dropped) still applies to every container |
| `rbac` | Not surfaced | Chart defaults retained |
| `serviceAccount` | Derived (annotated for Workload Identity); `n8n_image_pull_secrets` (indirectly, via ownership transfer) | The chart creates `var.n8n_kube_svc_account` by default. With pull secrets set, the module takes over `serviceAccount.create = false` and `name = <n8n_kube_svc_account>-pull`, a module-managed account that carries the secrets and the Workload Identity annotation |
| `networkPolicy` | Not surfaced | No `NetworkPolicy` resource is created by this module |
| `probes` | Not surfaced (chart defaults retained) | Worker liveness/readiness/startup default to the queue health HTTP endpoint since #233 (previously an always-true `pgrep` exec check); the module sets no `probes.worker.*` override |
| `lifecycle` | `n8n_termination_grace_period` (main preStop only) | |
| `hpa` | `n8n_main_hpa_*`, standalone webhook HPA | |
| `keda` | `n8n_worker_keda_enabled`, worker KEDA tuning inputs, `n8n_worker_keda_pause`/`n8n_worker_keda_paused_replica_count` | `keda.webhookProcessor.*` (including its `pause`) is not surfaced: webhook processors are scaled by the module's own external HPA (`scaling.tf`), so no chart `ScaledObject` exists for it |
| `pdb` | Not set by the module; chart default (`pdb.enabled: true`, `pdb.minAvailable: 1`) | Chart-gated (decision 0004): renders a main PodDisruptionBudget only when main can run more than one pod (effective replicas > 1, or `hpa.main` enabled with `minReplicas` > 1); at one main replica the chart renders no PDB, so node drains are not blocked |
| `webhook` | `n8n_webhook_url` (via `webhook.url`); see `webhookProcessor` for the replica/resource surface | Chart 2.0 renders `N8N_WEBHOOK_URL` from `webhook.url` itself (decision 0012); the module no longer emits that variable as a literal. `webhook.timeout` was retired in 2.0 (never read by n8n) and is not set |
| `editor` | `n8n_fqdn` (via `editor.url`) | New top-level key in chart 2.0. The module always sets `editor.url = "https://<n8n_fqdn>"`, so the chart renders `N8N_EDITOR_BASE_URL` itself; the module no longer emits that variable as a literal |
| `executions` | `n8n_execution_timeout`, `n8n_execution_timeout_max`, `n8n_execution_concurrency_limit`, `n8n_executions_data_save_*` | |
| `env` | `n8n_extra_env`, `n8n_worker_extra_env`, `n8n_license_cert_secret_ref`, `n8n_otel_exporter_otlp_headers_secret_ref`, `n8n_log_streaming_destinations_secret_ref` (the three `*_secret_ref` inputs render as `secretKeyRef` entries, which the chart keeps out of its env ConfigMap), `n8n_proxy_hops`, and the module's large set of dedicated `N8N_*`/`DB_*`/`QUEUE_*` inputs (via `env.shared`/`env.worker`) | Replaces 1.x's nine `extraEnv` lists (`config.extraEnv`, `queueMode.workerExtraEnv`, etc., all retired in 2.0). Most application-level tuning flows through `env.shared` as environment variables, not chart-native config keys. The module uses `env.shared`, `env.worker`, and `env.taskRunner` for the task-runner timeout; it has nothing component-specific for `env.main` or `env.webhookProcessor` |
| `chartEnvOverrides` | Not surfaced | New top-level key in chart 2.0 (deliberately overrides a variable the chart itself computes). The module never needs to override a chart-computed variable, so it is always empty |
| `envFrom` | Not surfaced | New top-level key in chart 2.0 (load a whole ConfigMap/Secret per component). No caller need identified |
| `config` | `n8n_timezone` (`config.timezone`) | In chart 1.x this also carried `config.extraEnv`; chart 2.0 retired that list (see `env` above). `config.timezone` is the only key left under `config` |
| `license` | `n8n_license_key`, `n8n_license_key_secret_ref`, `n8n_license_cert_secret_ref` (cert path renders through `env.shared` as an `N8N_LICENSE_CERT` `secretKeyRef` entry instead of `license.existingSecret`) | |
| `secretRefs` | Derived (`local.effective_core_secret_name`) | Chart 2.0 reads only `N8N_ENCRYPTION_KEY` from the core Secret referenced by `secretRefs.existingSecret`. The module-managed core Secret still carries `N8N_HOST`/`N8N_PORT`/`N8N_PROTOCOL` so chart 1.x pods can start during the upgrade; the license is supplied through the separate `license.existingSecret`, not this Secret. `secretRefs.env.N8N_HOST`/`N8N_PORT`/`N8N_PROTOCOL` were retired in chart 2.0 (`N8N_PORT` now comes from `service.port`, host/protocol from `editor.url`/`webhook.url`) and the module never sets them |
| `database` | `postgres_*` inputs, `n8n_database_*` external-database inputs, `db_postgresdb_ssl_ca_pem` (`database.ssl.*`) | `database.ssl` is set only while a PostgreSQL CA is delivered (`enabled = true`, `rejectUnauthorized = true`, `ca`); chart 2.0 renders `DB_POSTGRESDB_SSL_ENABLED`/`DB_POSTGRESDB_SSL_CA` from those chart-native keys itself, but the module still emits `DB_POSTGRESDB_SSL_REJECT_UNAUTHORIZED=true` directly in `env.shared` on this path (the chart only renders that name itself when `rejectUnauthorized` is `false`, which the CA path never sets, so there is no collision). On the non-CA `db_postgresdb_ssl_enabled = true` path, `database.ssl.enabled` stays `false` and the module sets both `DB_POSTGRESDB_SSL_ENABLED`/`DB_POSTGRESDB_SSL_REJECT_UNAUTHORIZED` directly in `env.shared`, since the chart does not own those names there. `database.ssl.cert`/`key` (client certificates) are not surfaced. See [`docs/postgresql-tls.md`](./postgresql-tls.md) |
| `redis` | `redis_*` inputs, KEDA/queue wiring, `n8n_queue_worker_lock_duration`/`n8n_queue_worker_lock_renew_time`/`n8n_queue_worker_stalled_interval`/`n8n_graceful_shutdown_timeout` (`redis.worker.*`) | `redis.worker.maxStalledCount` is not surfaced. `redis.healthCheck.*` (new in #233, worker probe endpoint) is left at the chart's own default (enabled, port 5678) |
| `s3` | `gcs_*` inputs (S3-compatible driver over GCS + HMAC) | |

## Verifying this table

```bash
tests/scripts/check-helm-chart-coverage.sh
```

Requires `helm` on `PATH`; pulls the pinned chart from the public OCI
registry (no credentials). Fails if the chart version this file names above
disagrees with `variables.tf`'s `n8n_chart_version` default, or if the
chart's actual `values.yaml` has a top-level key not listed in the table
above.

`N8N_CHART_DIR=/path/to/n8n-hosting/charts/n8n tests/scripts/check-helm-chart-coverage.sh`
reads that local chart checkout's `values.yaml` instead of pulling the
pinned OCI chart. If the local `Chart.yaml` version differs from the pin, the script warns but continues against the local values. Use this to check an unreleased chart change (a local
clone of `main`, or a release candidate) ahead of a version bump; `v2.0.0`
itself is a tagged, published release.
The declared-version-vs-`variables.tf` guard still runs either way.

# Upgrading n8n

This guide covers behavior changes introduced by
`add-google-parity-through-aws-0-4-0` that affect an existing deployment:
GKE cluster replacement, resource-address changes that need a manual
`terraform state mv`, topology
transitions, newly reserved environment variable names, reference-only
configuration that needs a manual restart, corrected canonical URLs, Redis
prefix/persistence transitions, and the chart's existing replica-floor reset
behavior.

This module is pre-1.0 and, as stated in
[README.md, Stability & versioning](../README.md#stability--versioning), no
tagged version has shipped this interface yet: there is no automatic state
migration for any change below. Apply the manual steps in this guide yourself,
or start a fresh `terraform apply` against new state. See
[`versioning.md`](./versioning.md) for the full inventory of every provider,
chart, and CI-toolchain pin this module makes and which bump tier each falls
into.

## Moving from chart 1.x to 2.0

**Breaking module release.** The default `n8n_chart_version` moves to
`2.0.0`, tracking n8n-hosting's chart 2.0 line. This module drops chart 1.x
support with this release: there is no dual 1.x/2.x code path, and a chart
pinned below `2.0.0` is no longer supported.

Chart 2.0 shipped as the tagged
[`v2.0.0`](https://github.com/n8n-io/n8n-hosting/releases/tag/v2.0.0)
release. This module's chart 2.0 support is verified directly against that
tag (`N8N_CHART_DIR` pointed at a `v2.0.0` checkout) and folds in every
chart-2.0-line change, not only the env-maps change below:
[#180](https://github.com/n8n-io/n8n-hosting/pull/180) (native
`imagePullSecrets`, which this module deliberately does not use; see
[Image pull Secrets keep the module-managed ServiceAccount](#image-pull-secrets-keep-the-module-managed-serviceaccount)),
[#241](https://github.com/n8n-io/n8n-hosting/pull/241) (workers and webhook
processors start through the image entrypoint),
[#233](https://github.com/n8n-io/n8n-hosting/pull/233) (worker probes move
to the queue health endpoint),
[#247](https://github.com/n8n-io/n8n-hosting/pull/247) (the chart fails the
render on a retired values key instead of silently ignoring it), and
[#250](https://github.com/n8n-io/n8n-hosting/pull/250) (env delivered as
per-component maps, below). `database.useExternal`, `redis.useExternal`,
and `s3.storage.mode` are also retired as of `v2.0.0` and are not set by
this module. n8n-hosting `main` has since moved past `v2.0.0`
(`homeEmptyDir`, n8n-hosting#316, not surfaced by this module; appVersion
bumps); re-read the chart's own
[`UPGRADING.md`](https://github.com/n8n-io/n8n-hosting/blob/main/charts/n8n/UPGRADING.md)
before picking up a newer chart pin.

**At a glance.** Each item is covered in detail below.

- **n8n moves to 3.x, and its database migration is one-way.** Back up the
  database first; a Helm rollback cannot undo it. See
  [n8n 3.0 and the one-way database migration](#n8n-30-and-the-one-way-database-migration).
- **`n8n_image_tag` must read as n8n 3.x, or stay unset.** The plan fails on
  a pinned n8n 2.x tag. See
  [`n8n_image_tag` must read as n8n 3.x](#n8n_image_tag-must-read-as-n8n-3x).
- **A failed upgrade no longer rolls itself back by default**
  (`n8n_helm_atomic`, default `false`). See
  [n8n 3.0 and the one-way database migration](#n8n-30-and-the-one-way-database-migration).
- **Pruning can only be turned off with `n8n_pruning_enabled = false`** now,
  not through `n8n_extra_env`. See
  [Pruning needs `n8n_pruning_enabled`](#pruning-needs-n8n_pruning_enabled).
- **Code node tasks stop after 60 seconds**, n8n 3.x's own default, instead
  of the `300` this module used to pin. Set `n8n_task_runner_timeout = 300`
  to keep the old limit. See
  [Task runner timeout follows n8n's own default](#task-runner-timeout-follows-n8ns-own-default).
- **Workers run 10 executions at a time by default**, not 100
  (`n8n_execution_concurrency_limit` now defaults to `-1`). If you left the
  limit at its default, set `n8n_execution_concurrency_limit = 100` to keep
  the old ceiling, and
  remove `n8n_worker_concurrency` if you set it: the two can no longer be
  combined. See
  [`n8n_worker_concurrency` and `n8n_execution_concurrency_limit` are mutually exclusive](#n8n_worker_concurrency-and-n8n_execution_concurrency_limit-are-mutually-exclusive).
- **The task runner token moves to its own Secret**,
  `n8n-task-runner-token`. See
  [Task runner token moves to its own Secret](#task-runner-token-moves-to-its-own-secret).
- **`n8n_task_runner_python_enabled` is deprecated; `false` fails the
  plan.** The runner image alone now decides whether Python runs. See
  [Python task runner support follows the runner image](#python-task-runner-support-follows-the-runner-image).
- **Several chart values are retired** and no longer sent. See
  [Retired chart values](#retired-chart-values).
- **The core Secret keeps `N8N_HOST`, `N8N_PORT`, and `N8N_PROTOCOL`** so
  chart 1.x pods can still start during the upgrade. Do not remove them
  from a caller-owned core Secret yet. See
  [Core Secret: chart 2.0 reads only the encryption key](#core-secret-chart-20-reads-only-the-encryption-key).
- **Chart 2.0 renders literal env values into a ConfigMap.** Move OTLP
  headers and log streaming destinations that carry credentials to the new
  `*_secret_ref` inputs. See
  [Credential-bearing env values move to Secret references](#credential-bearing-env-values-move-to-secret-references).
- **`n8n_chart_version` rejects the `2.0.0-rc.N` release candidates.** Use
  `2.0.0` or later.

### n8n 3.0 and the one-way database migration

Chart `2.0.0`'s default image is n8n `3.4.1`. With `n8n_image_tag` left
unset (the default), this upgrade also moves n8n from 2.x to 3.x. n8n 3.0
changes the database on its first start, and n8n 2.x cannot run against it
afterwards, so going back means restoring a database backup, not a Helm
rollback. Before you apply:

1. In n8n 2.x, open **Settings > Migration Report** as an owner or admin,
   and fix what it marks "Upgrade blocked" and "Executions will fail". See
   n8n's
   [Migration Report guide](https://docs.n8n.io/changelog/v30-migration-tool)
   and [3.0 breaking changes](https://docs.n8n.io/changelog/v30-breaking-changes/).
2. Back up the database, and keep the encryption key with the backup.
3. If your database is large, consider raising `n8n_helm_timeout` for this
   apply: n8n 3.0 runs its migrations when the first main pod starts, and
   the apply fails if the release is not ready within the timeout.

`n8n_helm_atomic` (default `false`) controls whether a *failed* upgrade
rolls itself back automatically. Before this input, the Helm release was
always `atomic = true, cleanup_on_fail = true`. An automatic rollback
restores the previous Kubernetes objects but never the database: once n8n
3.0 has migrated it, an automatic rollback would start the older, now
rolled-back n8n 2.x release against a schema it cannot run on. With the new
default, a failed upgrade instead fails the apply and leaves the release as
it is, for you to inspect and fix forward or roll back by hand (restoring
the database first). Set `n8n_helm_atomic = true` only for a deployment
where restoring the previous release is always safe, for example a change
that touches no database migration.

#### Rolling back to n8n 2.x

n8n 2.x cannot run against a database that n8n 3.x has migrated, so a
rollback restores the database first and the module version second. Only
main pods run database migrations: if a main starts while or after the
restore runs, it can migrate the restored database again. Workers and webhook
processors do not migrate, but while they run they can take jobs and cause
side effects (sent emails, API calls) that a database restore cannot undo.
So stop every n8n pod before you restore.

A live test on GKE ran these steps exactly as written, from this module's
chart 2.0 release back to its chart 1.16.0 release, and n8n 2.x came back
with the data from the backup.

1. **Stop all n8n pods.** Executions in flight are interrupted, and webhooks
   fail until the rollback finishes, so plan a maintenance window. Pause the
   worker autoscaler first, otherwise KEDA scales the workers back up. The
   main and webhook-processor HorizontalPodAutoscalers do not scale a
   Deployment up from 0.

   ```bash
   NS=<n8n_kube_namespace>
   kubectl -n "$NS" annotate scaledobject n8n-worker \
     autoscaling.keda.sh/paused-replicas=0 --overwrite
   kubectl -n "$NS" scale deployment/n8n-main deployment/n8n-webhook-processor \
     deployment/n8n-worker --replicas=0
   kubectl -n "$NS" wait --for=delete pod \
     -l app.kubernetes.io/name=n8n,app.kubernetes.io/instance=n8n --timeout=10m
   ```

   If you use `n8n_worker_pools`, pause and stop each pool the same way
   before the `wait` command. Each pool has its own ScaledObject and
   Deployment, both named `n8n-worker-<pool name>`, and resumes in step 4.
   Pools were not part of the tested run.

   ```bash
   kubectl -n "$NS" annotate scaledobject n8n-worker-<pool name> \
     autoscaling.keda.sh/paused-replicas=0 --overwrite
   kubectl -n "$NS" scale deployment/n8n-worker-<pool name> --replicas=0
   ```

   The `annotate` command can print two KEDA warnings, that
   `PollingInterval` and `CooldownPeriod` are configured but not relevant.
   They are harmless: KEDA notes that a paused ScaledObject does not poll.

2. **Restore the backup you took before the upgrade.** A Cloud SQL restore
   replaces the **whole target instance**: every database on it returns to
   the time of the backup, and every change made since, including executions
   that ran on n8n 3.x, is lost. The module-managed instance holds only the
   n8n database unless you added others; check before you restore. Confirm
   the project, instance name and backup ID. A restore of a small database
   took 8 to 10 minutes in testing.

   ```bash
   gcloud sql backups restore <backup-id> --restore-instance=<instance-name>
   ```

   The command asks for confirmation before it overwrites the instance. Add
   `--quiet` to skip the prompt when you run it from a script.

   For an external PostgreSQL server, restore only the n8n database with
   that server's own tools.

3. **Apply the previous module version** with the same inputs as before the
   upgrade, including its `n8n_chart_version`. The plan shows the Helm
   release going back to the previous chart, plus any resources this
   release added or changed (for example the task-runner token Secret). The
   restore itself shows only as refresh drift on the Cloud SQL instance.
   The Helm upgrade sets the main and webhook-processor replica counts again,
   so those pods start on the restored database. Webhook processors accept
   webhooks again from this point, but the workers stay paused until step 4,
   so new jobs wait in the queue until then (about 40 seconds in testing).

   Module versions before this release always set `atomic = true` on the
   Helm release. If this apply fails, Helm rolls the release back to the
   chart 2.0 revision and starts n8n 3.x mains, which migrate the restored
   database again. Raise `n8n_helm_timeout` for this apply if the cluster is
   slow to start pods. If the apply fails anyway, go back to step 1, restore
   the backup again, and retry.

4. **Resume the workers.** Remove the pause annotation; KEDA then scales the
   workers back to their configured minimum. A Helm upgrade does not remove
   an annotation added with `kubectl`, so this step is required.

   ```bash
   kubectl -n "$NS" annotate scaledobject n8n-worker autoscaling.keda.sh/paused-replicas-
   ```

   Remove the annotation from each worker pool's ScaledObject too, or that
   pool stays at 0 workers:

   ```bash
   kubectl -n "$NS" annotate scaledobject n8n-worker-<pool name> autoscaling.keda.sh/paused-replicas-
   ```

5. **Check the result.** The pods report the previous n8n version, and
   workflows, credentials and execution history match the state at the time
   of the backup. Credentials only decrypt if the encryption key is the one
   that was in use when the backup was taken; the module keeps its key across
   upgrades, so this holds unless you changed `n8n_encryption_key` or the core
   Secret in between. Run `terraform plan` once more and expect no changes.

### `n8n_image_tag` must read as n8n 3.x

Chart `2.0.0` configures task runners the way n8n 3.x expects
(`N8N_RUNNERS_MODE=external` on main, no runner token on main, no
`OFFLOAD_MANUAL_EXECUTIONS_TO_WORKERS`). An n8n 2.x main then starts a task
runner anyway and stops at startup with a missing-auth-token error, so the
release never becomes ready. `n8n_chart_version`'s own validation already
requires chart major 2 or higher for every deployment (see "Moving from
chart 1.x to 2.0" above), so `terraform plan` now unconditionally fails
whenever `n8n_image_tag` reads as a version below `3.0` (a precondition on
`helm_release.n8n`), with no exemption. For a custom image
(`n8n_image_repository` set) whose `n8n_image_tag` carries no version, the
check instead reads `n8n_task_runner_image_tag` — but only while task
runners are enabled (`n8n_task_runners_enabled`, the default) and that
input is itself set, since that is where this module's docs tell you to
put the underlying n8n version. With task runners disabled, or
`n8n_task_runner_image_tag` left null, an unversioned custom
`n8n_image_tag` is not checked at all and the plan proceeds unverified. An
unset `n8n_image_tag` is never checked either way: the chart's own n8n 3.x
`appVersion` applies.

### Pruning needs `n8n_pruning_enabled`

Chart 2.0 computes `EXECUTIONS_DATA_PRUNE` from the new
`n8n_pruning_enabled` input (default `true`) and fails the render if
`n8n_extra_env`/`n8n_worker_extra_env` also set it, where chart 1.x let a
duplicate entry silently win. If you previously turned pruning off by
setting `EXECUTIONS_DATA_PRUNE = "false"` through `n8n_extra_env`, remove
that entry before you apply: leaving it in place does not turn pruning back
on, it fails the Helm render outright (chart 2.0 rejects the duplicate), so
the apply cannot proceed at all until it is removed. Set
`n8n_pruning_enabled = false` in its place
(`n8n_pruning_max_age`/`n8n_pruning_max_count` still govern what gets
pruned).

### Task runner timeout follows n8n's own default

`n8n_task_runner_timeout` now defaults to `null` (was `300`): the module
then sends no `N8N_RUNNERS_TASK_TIMEOUT`, and n8n's own default applies, 60
seconds on n8n 3.x (down from n8n 2.x's 300). Set `n8n_task_runner_timeout
= 300` to keep the old limit. While set, the value now also reaches the
task-runner sidecar's own `env.taskRunner` map, because the runner applies
the limit too and `env.shared` does not reach it; this is distinct from
`n8n_task_runner_request_timeout`, which bounds how long n8n waits for a
runner to accept a task in the first place, not how long the task itself
may run.

### Python task runner support follows the runner image

Chart 2.0 removed `taskRunners.nativePythonRunner`: the task-runner image
alone now decides whether Python code execution is available, and the
chart's default image (`n8nio/runners`) runs it. `n8n_task_runner_python_enabled`
is deprecated: `true` (the default) still plans and has no effect; `false`
now fails the plan, where it previously disabled the native Python runner.
Use a task-runner image that omits Python instead
(`n8n_task_runner_image_repository`/`n8n_task_runner_image_tag`) if you
need Python disabled.

### Environment variables move to per-component maps internally

Chart 2.0 removes the `extraEnv`/`extraEnvFrom` lists the module previously
injected its environment through (`config.extraEnv`,
`queueMode.workerExtraEnv`, and friends) and replaces them with one flat
map per component (`env.shared`, `env.main`, `env.worker`,
`env.webhookProcessor`, `env.taskRunner`; see the chart's
[decision 0012](https://github.com/n8n-io/n8n-hosting/blob/main/charts/n8n/decisions/0012-env-as-per-component-maps.md)).
A render fails outright, naming the key, if any retired list still has
entries
([decision 0020](https://github.com/n8n-io/n8n-hosting/blob/main/charts/n8n/decisions/0020-retired-values-keys-fail-the-render.md)),
so there is no silent drop.

**This module's own input interface for environment variables does not
change.** `n8n_extra_env`, `n8n_worker_extra_env`, and each
`n8n_worker_pools[*].extra_env` entry still take the same
`{ name, value }` object list; the module now folds those lists into the
chart's `env.shared`/`env.worker` maps instead of `config.extraEnv`/
`queueMode.workerExtraEnv` internally. `env.shared` reaches main, worker,
and webhook-processor pods, but not the task-runner sidecar, matching the
reach `config.extraEnv` already had. The offline license certificate
(`n8n_license_cert_secret_ref`), the TLS proxy hop count
(`n8n_proxy_hops`), and the extra-CA bundle's `NODE_EXTRA_CA_CERTS` entry
(`db_postgresdb_ssl_ca_pem`/Memorystore TLS) move the same way, from
`config.extraEnv` list entries to `env.shared` map entries; none of these
inputs' own interface changes.

### Core Secret: chart 2.0 reads only the encryption key

Chart 2.0 reads only `N8N_ENCRYPTION_KEY` from the core Secret
(`secretRefs.existingSecret`, `existing_n8n_core_secret_name`). It no
longer reads `N8N_HOST`, `N8N_PORT`, or `N8N_PROTOCOL`: the port comes from
`service.port`, and the public URLs come from `editor.url`/`webhook.url`
(see [Public URLs must be explicit](#public-urls-must-be-explicit)).

The module-managed core Secret still carries all three keys, with the same
values as before. Terraform updates this Secret before it upgrades the Helm
release, and a Helm rollback does not restore a Terraform-owned Secret.
Chart 1.x main and webhook-processor pods read the three keys as required
values. Without them, any chart 1.x pod that starts during the upgrade
stays in `CreateContainerConfigError`: a crash restart, a pod added by an
autoscaler, or a manual rollback to the 1.x revision. Chart 2.0 ignores the
keys, so keeping them costs nothing. terraform-aws-n8n and
terraform-azurerm-n8n keep them for the same reason.

If you supply `existing_n8n_core_secret_name`, keep the three keys in your
Secret too, until rolling back to a chart 1.x release is no longer
something you need. Chart 2.0 renders it without error either way.

### Credential-bearing env values move to Secret references

Chart 2.0 renders every literal `env.shared` value into the n8n env
ConfigMap, which every n8n container loads with `envFrom`. Under chart 1.x,
the same values were literal entries in each Deployment's pod spec. Two
inputs commonly carry credentials:

- `n8n_otel_exporter_otlp_headers` (`N8N_OTEL_EXPORTER_OTLP_HEADERS`), for
  example a collector bearer token.
- `n8n_log_streaming_destinations` (`N8N_LOG_STREAMING_DESTINATIONS`), for
  example webhook headers or a Sentry DSN.

After the upgrade, anyone who can read ConfigMaps in the n8n namespace can
read these values. Both are also stored in Terraform state and in the Helm
release.

Two new inputs keep the value in a Kubernetes Secret you own instead:

- `n8n_otel_exporter_otlp_headers_secret_ref` (`{ name, key }`, `key`
  defaults to `headers`). The Secret holds the same header string.
- `n8n_log_streaming_destinations_secret_ref` (`{ name, key }`, `key`
  defaults to `destinations`). The Secret holds the complete JSON array
  that `n8n_log_streaming_destinations` would have been encoded into.

The module renders each as a `secretKeyRef`, which chart 2.0 puts in each
n8n container's own `env` list, not the ConfigMap. The value never enters
Terraform state or the Helm release. Each is mutually exclusive with its
literal input, and each is ignored while its master switch
(`n8n_otel_enabled`, `n8n_log_streaming_managed_by_env`) is off.

To switch, create the Secret in the n8n namespace first, then set the
`*_secret_ref` input and clear the literal input in the same apply. The
module does not check that the Secret or key exists. A missing key shows up
only as pods stuck in `CreateContainerConfigError`.

When you later rotate the credential, an update to the same Secret name and
key does not restart the pods: running containers keep the old value. Roll
the n8n main, worker, and webhook-processor Deployments after the update, or
point the `*_secret_ref` input at a new Secret name, which changes the pod
templates and rolls them. Revoke the old credential only after the new one
works.

Switching inputs stops this module from storing the value. It does not
remove the literal from older state snapshots, saved plan files, or earlier
Helm release revisions.

### Task runner token moves to its own Secret

Chart 2.0 removed `taskRunners.authToken.value`
(`values.schema.json`); the chart now reads the token only through
`taskRunners.authToken.existingSecret`/`existingSecretKey`, or falls back to
`N8N_RUNNERS_AUTH_TOKEN` in the core Secret. This module creates its own
dedicated Secret, `n8n-task-runner-token` (key `N8N_RUNNERS_AUTH_TOKEN`),
independent of `existing_n8n_core_secret_name` so the token keeps working
even when the caller owns the core Secret. The token value does not change:
`random_password.task_runner_token` stays in state. If anything outside this
module previously read the token from a literal Helm value, repoint it at
the `n8n-task-runner-token` Secret before you upgrade.

### Public URLs must be explicit

In chart 1.x, n8n fell back to building its public URLs from `N8N_HOST`/
`N8N_PROTOCOL` when no `editor.url`, `webhook.url`, or ingress host was set.
This module already sets `n8n_webhook_url` (`N8N_WEBHOOK_URL`) and the
editor base URL explicitly (see
[Corrected canonical URLs](#corrected-canonical-urls) below), so an
existing deployment on this module is not relying on the old fallback.
Without those, chart 2.0 builds URLs from `localhost` instead, so the
webhook and OAuth callback URLs n8n reports would point at `localhost`.

### `n8n_worker_concurrency` and `n8n_execution_concurrency_limit` are mutually exclusive

Chart 2.0 fails the render if `queueMode.workerConcurrency` is set together
with `N8N_CONCURRENCY_PRODUCTION_LIMIT` (in `env.shared`/`env.worker`) in
queue mode, which this module always runs. n8n applies the production limit
as each worker's concurrency directly in that case, so a separate
`--concurrency` flag is redundant as well as rejected.

Accordingly, `n8n_worker_concurrency` now defaults to `null` (was `10`; no
`--concurrency` flag, n8n's own default of 10) and the module rejects a plan
that sets it while `n8n_execution_concurrency_limit` is not `-1`. Pick one:

- `n8n_execution_concurrency_limit = <n>` (and `n8n_worker_concurrency`
  unset) caps every worker that reads `env.worker` at `<n>`. Worker pools
  may not; see below.
- `n8n_worker_concurrency = <n>` with `n8n_execution_concurrency_limit`
  left at `-1` sets an explicit `--concurrency` on the chart's default
  worker Deployment, with no production limit.

`n8n_worker_pools[*].concurrency` is removed (see below for what pools run
at now). Separately, **`n8n_execution_concurrency_limit`
now defaults to `-1`** (n8n's own "unlimited" sentinel, was `100`), so a
worker you leave at both defaults now runs at n8n's own built-in
concurrency of 10 instead of the `100` this module previously pinned. Set
`n8n_execution_concurrency_limit = 100` to keep the old ceiling.

#### Keeping your 0.2.0 concurrency

In 0.2.0, the production limit always won: n8n ignored
`n8n_worker_concurrency` whenever `n8n_execution_concurrency_limit` was not
`-1`, and the limit defaulted to `100`. Find the row that matches your 0.2.0
configuration. The table covers the chart's default worker Deployment and
assumes no `N8N_CONCURRENCY_PRODUCTION_LIMIT` in your extra env inputs:

| Your 0.2.0 configuration | 0.2.0 effective concurrency | What to set now |
| --- | --- | --- |
| Neither input set | 100 | `n8n_execution_concurrency_limit = 100` |
| Only `n8n_execution_concurrency_limit` set | The limit (10 at `-1`) | No change |
| Only `n8n_worker_concurrency` set | 100 (the default limit) | Remove `n8n_worker_concurrency` and set `n8n_execution_concurrency_limit = 100` |
| Both set, limit not `-1` (for example 0.2.0's `examples/medium`, 15 and 200, or `examples/large`, 20 and 400) | The limit | Remove `n8n_worker_concurrency` and keep the limit |
| `n8n_worker_concurrency` set and the limit at `-1` | `n8n_worker_concurrency` | No change |

The third row needs attention: it plans cleanly without changes, but the
default worker then runs at your `n8n_worker_concurrency` value instead of
100.

Worker pools work differently. In 0.2.0, with the limit at `-1`, each pool
ran at its own `concurrency`, or inherited `n8n_worker_concurrency`. Both
are gone for pools: `n8n_worker_concurrency` now reaches only the default
worker Deployment. The module sends `n8n_execution_concurrency_limit` only
in `env.worker`, and the only published pool chart build (a pre-2.0
preview) ignores `env.worker`. Pools on that build run at n8n's own default
of 10 unless a pool's own `extra_env` sets
`N8N_CONCURRENCY_PRODUCTION_LIMIT`. There is no typed input for a per-pool
value. A stock chart 2.x does not render pools at all (see
`examples/worker-pools/README.md`).

### Every pod rolls once

Every n8n pod restarts once on the upgrade apply, because its environment
moves into the new per-component ConfigMaps. This is in addition to, not a
replacement for, the chart's existing
[replica-floor reset on every Helm upgrade](#replica-floor-reset-on-every-helm-upgrade):
expect main and webhook-processor replicas to drop back to their configured
floor on this apply too. KEDA-owned worker replica counts remain unaffected by the
replica-floor reset, but their pod templates still roll with the environment-map change.

### Render before you upgrade

Chart 2.0's own values validation reports every retired key in one render
instead of failing on the first. Before running `terraform apply` against
the new chart version, render this module's effective values with
`helm template` against the pinned chart and work through every reported
key, rather than discovering them one `apply` at a time.

### Image pull Secrets keep the module-managed ServiceAccount

Chart 2.0 can render `imagePullSecrets` on every n8n pod itself
([n8n-hosting#180](https://github.com/n8n-io/n8n-hosting/pull/180)). This
module does not use that value. With `n8n_image_pull_secrets` set, it keeps
the chart 1.x arrangement: it creates its own ServiceAccount,
`<n8n_kube_svc_account>-pull`, with the pull secrets attached and the
Workload Identity annotation, and the pods run as that account.

Switching to the chart's value would change the pods' ServiceAccount, and so
their Workload Identity principal. Terraform would delete the old account
and replace the binding before Helm replaces the pods. A live upgrade test
measured up to about 3 minutes 43 seconds in which the running pods got no
Google credentials from the metadata server. Anything that uses the pod's
Google identity fails during that window, for example application default
credentials in workflows, Cloud SQL IAM authentication, or Google API calls.

So when `n8n_image_pull_secrets` was already set before the upgrade and
stays set, the upgrade changes neither the ServiceAccount nor its Workload
Identity binding. Setting it for the first time, or clearing it, still
switches the pods between the chart's account and `<n8n_kube_svc_account>-pull`,
on any module version; make that change in its own apply, at a quiet time.
terraform-aws-n8n keeps its takeover for the same reason.

### Workers and webhook processors start through the image entrypoint

Worker and webhook-processor containers no longer set `command: ["n8n"]`,
so they start through the image's own entrypoint, the same way main always
has
([n8n-hosting#241](https://github.com/n8n-io/n8n-hosting/pull/241)). This
module sets no container `command` of its own, so no module input changes.
If you run a custom image (`n8n_image_repository`) that replaces the n8n
image's `ENTRYPOINT` without passing its arguments on to `n8n`, worker and
webhook-processor pods will not start their role after this upgrade; an
image built `FROM n8nio/n8n` that keeps the inherited entrypoint is
unaffected. Pods mounting `/opt/custom-certificates` (not something this
module wires up directly) now trust it on every role, not just main.

### Worker probes move to the queue health endpoint

Worker liveness and readiness probes move from an exec check that always
passed (`pgrep -f 'n8n worker'` matches the probe's own shell) to the n8n
queue health HTTP endpoint on `redis.healthCheck.port`, plus a new startup
probe on the same endpoint
([n8n-hosting#233](https://github.com/n8n-io/n8n-hosting/pull/233)). This
module sets no `probes.worker.*` or `redis.healthCheck.*` value, so it
picks up the chart's new default. After this upgrade, a worker that has
lost its database or Redis connection actually drops out of `Ready`
(`/healthz/readiness` answers 503) instead of staying marked healthy
forever; a worker whose health endpoint is not up within the startup
budget (30 attempts, 10 seconds apart) is restarted. Expect a one-time
worker rollout on this upgrade as part of the same rollout described
in [Every pod rolls once](#every-pod-rolls-once), not a second one: both
changes land in the same Helm upgrade, so Kubernetes applies one combined
worker pod-template update.

### License no longer requires its own Secret alongside an existing core Secret

Earlier releases of this module required `n8n_license_key_secret_ref`
whenever `existing_n8n_core_secret_name` was set, on the theory that the
chart's core-Secret contract required it. It does not: the chart's only
license/Secret-name rule is that `license.activationKey` and
`secretRefs.existingSecret` must not name the same Secret, and this module
never sets `license.activationKey` (a direct `n8n_license_key` always wraps
into the module's own `kubernetes_secret.n8n_license`, read via
`license.existingSecret`). That module-invented coupling is removed:
`existing_n8n_core_secret_name` and a direct `n8n_license_key` now plan
cleanly together. `n8n_license_key`, `n8n_license_key_secret_ref`, and
`n8n_license_cert_secret_ref` remain mutually exclusive with each other,
independent of core-Secret ownership.

### Main PodDisruptionBudget follows the chart

The module no longer sets `pdb.enabled`/`pdb.minAvailable` at all; the
chart's own default (`pdb.enabled: true`, `pdb.minAvailable: 1`) applies,
gated by the chart's own render condition
([decision 0004](https://github.com/n8n-io/n8n-hosting/blob/main/charts/n8n/decisions/0004-pdb-needs-a-second-main-pod.md)):
a main `PodDisruptionBudget` renders only when main can run more than one
pod (effective main replicas > 1, or `hpa.main` enabled with
`minReplicas > 1`). Single-main no longer has any main PDB at all: Helm
deletes the earlier `minAvailable: 0` PDB this module used to set on this
upgrade, since the chart itself renders none at one replica; node-drain
behavior for the single main pod is unchanged (drains could always evict
it, now because no PDB exists instead of a permissive one). Multi-main is
unchanged: the chart's `minAvailable: 1` floor still applies. Note the
chart's own caveat that a main `hpa` with `minReplicas: 1` still follows
`replicaCount` at render time, not the HPA's live replica count, so the
PDB gate is evaluated against the values you pass, not cluster state.

### Retired chart values

Chart 2.0 removed the following Helm values. This module no longer sends
any of them; a chart that still receives one (for example on a private
`n8n_chart_repository` mirror that has not picked up the retirement) fails
the render outright, naming the key, rather than silently ignoring it:

- `database.useExternal`, `redis.useExternal` - retired in favor of always
  rendering the module's own connection settings.
- `s3.storage.mode` - `s3.enabled` alone now selects the S3 binary-data
  mode.
- `taskRunners.broker.listenAddress` - the broker always listens on
  localhost, where the sidecar it talks to already runs.
- `taskRunners.authToken.value` - replaced by
  `taskRunners.authToken.existingSecret`; see
  [Task runner token moves to its own Secret](#task-runner-token-moves-to-its-own-secret).
- `taskRunners.nativePythonRunner` - replaced by the task-runner image
  itself deciding whether Python runs; see
  [Python task runner support follows the runner image](#python-task-runner-support-follows-the-runner-image).

## Google provider floor raised to ~> 8.9

**Breaking, every caller of the root module:** the `google` and
`google-beta` providers must now be `~> 8.9` (was `~> 8.0`), even with
`create_gke = false`. From provider 8.9.0, `remove_default_node_pool` is
deprecated, and the module uses the replacement: it creates the cluster
without a default node pool when the control-plane version supports it
(n8n-io/terraform-google-n8n#55).

What to change:

1. Change a root-module constraint only if it admits no version from
   8.9.0 up to (but not including) 9.0.0, for example `< 8.9` or an exact
   pin to 8.8.0. `~> 8.0` and an exact pin to 8.9.0 or later already work.
2. Run `terraform init -upgrade`. Your lock file must select 8.9.0 or
   later for both `google` and `google-beta`. Review the whole lock file
   diff, because other providers can move too.
3. Run `terraform plan` and read it before you apply.

What to expect on the first plan:

- **`gke_release_channel` is `REGULAR`, `RAPID`, or `EXTENDED` with no
  `gke_min_master_version`:** the cluster moves to the new shape. The plan
  shows one in-place change on `google_container_cluster.n8n`,
  `remove_default_node_pool = true -> null`, and no replacement. GKE
  already deleted the default pool when the cluster was created. Verified
  live on a cluster created by the previous module code on provider 8.7.0.
- **`STABLE` (the default) with no `gke_min_master_version`:** the module
  keeps the legacy shape, so the plan shows no default node pool change,
  and `terraform plan` still prints the provider's deprecation warning for
  `remove_default_node_pool`. `STABLE`'s default control-plane version was
  below `1.36.4-gke.1469000`, the version the new shape needs, when this
  was checked.
- **`gke_min_master_version` set:** it decides the shape on every channel,
  because the provider creates the cluster at that version. See
  `docs/versioning.md` for the exact rule.

`terraform validate` no longer prints the deprecation warning in either
shape. Terraform's validate-time scan only flags a literal value, not the
conditional the module now uses. `terraform plan` shows it for the legacy
shape.

Changing the channel or `gke_min_master_version` later, so the cluster
moves between shapes, plans no replacement: `initial_node_count` matters
only at creation and is in `lifecycle.ignore_changes`. Verified live.

### Rolling back

The risk depends on the `initial_node_count` stored in state, not on when
the cluster was created. A cluster created in the new shape stores `0`.
Earlier module versions send `1` and do not ignore it, so `terraform plan`
shows `initial_node_count = 0 -> 1 # forces replacement` on
`google_container_cluster.n8n`. A cluster that stores `1` (created before
this change, or created by this version in the legacy shape, such as the
default `STABLE` channel) has no replacement from this field.

Before you roll back, run `terraform plan -out=rollback.tfplan` with the
earlier module version and read `terraform show rollback.tfplan`. Stop if
it shows any replacement. `gke_deletion_protection = true` (the default)
makes a cluster replacement fail instead of destroying the cluster, but it
does not protect the separately managed node pool, and a failed apply can
leave other changes applied. Do not turn deletion protection off to get
past it. Keep the previous lock file and a backup of the state.

Not verified: a cluster created on provider 6.x.

## Moving to the PostgreSQL 18 default

`postgres_version` now defaults to `POSTGRES_18` (it was `POSTGRES_16`;
[#71](https://github.com/n8n-io/terraform-google-n8n/issues/71)). n8n 3.x
logs `Postgres 16 is outside the supported range` on every pod while it
runs on 16. Raising the version is not a replacement: the google provider
patches `database_version` in place, and Cloud SQL runs an in-place major
version upgrade that makes the instance unavailable while it runs. Cloud SQL
has no in-place downgrade.

What the next apply does depends on who owns the database:

| Database | Affected | To stay on 16 |
| --- | --- | --- |
| Module-managed (`create_postgres_instance = true`) | Only if `postgres_version` is not set. An existing pin stays in effect. | Set `postgres_version = "POSTGRES_16"` inside the `module "n8n"` block. The examples declare no `postgres_version` root variable, so setting it in `terraform.tfvars` has no effect. |
| Module-managed, restored or cloned from a source instance (`postgres_restore_source_instance_name` / `postgres_clone_source_instance_name`) | The plan fails if the source runs a different version than `postgres_version`. | Set `postgres_version` to the source's version. |
| External database (`create_postgres_instance = false`) | No | Nothing to do. `postgres_version` is ignored there. |

1. To keep the instance on 16, apply the pin from the table in the same
   change that upgrades the module. Then run `terraform plan` and confirm it
   shows no `database_version` change on `google_sql_database_instance.n8n`
   before you apply.
2. To upgrade, plan a maintenance window and read Google's
   [in-place major version upgrade guide](https://docs.cloud.google.com/sql/docs/postgres/upgrade-major-db-version-inplace),
   including its limitations and the pre-upgrade backup it takes.
3. Take an on-demand backup or a `pg_dump`, and back up the n8n encryption
   key. Then raise `postgres_version` to `POSTGRES_17` or `POSTGRES_18` and
   `terraform apply`. n8n cannot reach the database during the upgrade. On
   a `db-g1-small` instance with an empty n8n database (`examples/small`,
   us-east4, 16 to 18), the apply took 26 minutes: Cloud SQL first took a
   backup while the instance stayed up, then n8n lost the database for
   about 16 minutes. The n8n pods reconnected afterwards without a restart.
   Expect longer with more data. The google provider waits up to 90
   minutes for the upgrade (its default update timeout; this module sets no
   `timeouts` block). If Terraform times out, check
   `gcloud sql operations list --instance=<instance-name>`. If the upgrade
   is still running, wait for it to finish. Check the result and the
   instance's version, then run `terraform plan` before you apply again.
4. After the apply, confirm `terraform plan` shows no changes and that n8n
   pods start without the Postgres warning.

Pinning 16 only prevents the upgrade. It is not a rollback: after a
successful upgrade, setting the version back to `POSTGRES_16` does not
downgrade the instance. To go back, restore the pre-upgrade backup to a new
instance that runs `POSTGRES_16`, following Google's
[restore to the previous major version](https://docs.cloud.google.com/sql/docs/postgres/upgrade-major-db-version-inplace#restore-instance)
procedure. This module cannot do that restore for you:
`postgres_restore_source_instance_name` and
`postgres_clone_source_instance_name` require the source instance's current
version to match `postgres_version`, and after the upgrade the source
runs 18. Do the restore outside this module, and decide how n8n will reach
the recovery instance before you upgrade. The recovery instance does not contain
writes made after the backup. Keep the n8n encryption key that was in use
when the backup was taken, or n8n cannot decrypt the restored credentials.

## Google provider floor raised to ~> 8.0

**Breaking, every caller of the root module:** the `google` and `google-beta`
providers must now be `~> 8.0` (was `~> 6.23`). Widen any root-module
constraint that pins either to 6.x or 7.x, then run `terraform init -upgrade`
before `terraform plan`. The `modules/controllers` submodule itself declares
no `google` provider constraint (`modules/controllers/versions.tf` pins only
`kubernetes`/`helm`); its own
`modules/controllers/examples/direct-use` example separately pins `google`
to `~> 6.0` and is unaffected by this change.

What was checked:

- **Upgrade guides.** The provider's 7.0 upgrade guide has entries for
  `google_compute_router`, `google_compute_subnetwork`, `google_sql_user`,
  and `google_storage_bucket`, and the 8.0 guide has entries for
  `google_container_cluster` and `google_container_node_pool`. The module
  creates all of these, but none of the entries needs a configuration change
  here: the module sets `password_wo` and `password_wo_version` together,
  uses `log_config` rather than `enable_flow_logs`, and does not set or index
  `advertised_ip_ranges`, `retention_period`, the cluster's
  `enable_components` lists, or a node-pool `name_prefix`. The storage bucket
  change still affects state; see "Rolling back" below.
- **Existing state.** A real `examples/small` deployment (47 resources, Cloud
  SQL, Memorystore, GKE, Private Services Access, DNS) was applied with
  provider 6.50.0 and then planned with provider 8.7.0 against the same
  state: `No changes`, including the Private Services Access connection with
  its default `deletion_policy = "ABANDON"`. An in-place apply on 8.7.0
  (turning the deletion-protection flags off) changed four resources
  cleanly, and `terraform destroy` on 8.7.0 removed all 47 with no Private
  Services Access stall.
- **Provider behavior claims.** `docs/build-time-decisions.md` was re-checked
  against the provider source at `v8.7.0`. One fact changed:
  `private_cluster_config.enable_private_nodes` itself lost `ForceNew` and is
  now updated in place. The module still derives `master_ipv4_cidr_block`
  from `gke_enable_private_nodes` (`gke.tf`), and that field is still
  `ForceNew`. Turning private nodes on plans a cluster replacement when the
  configured control-plane CIDR differs from the value in state, for example
  on a cluster that never had private nodes. Turning them off sets the CIDR
  to `null`. The field is also `Computed`, so `null` keeps the stored value
  and the change is expected to plan as an in-place update. Neither
  direction was run against a real cluster. The row in that page now describes both
  directions. Everything else the page lists is unchanged.

What to expect on the first plan:

- **Default settings: no diff from the provider change.** After
  `terraform init -upgrade`, the provider upgrade itself plans no changes.
  If you are coming from 0.1.0, the same first plan also shows the one-time
  no-op update to `google_sql_user.n8n` described in
  [Terraform CLI floor raised to >= 1.13](#terraform-cli-floor-raised-to--113).
  A `terraform apply -refresh-only` records new computed
  attributes from the 8.x schema in state. It changes no infrastructure, but
  it does make the state unreadable for 6.x (see "Rolling back" below).
- **`psa_connection_abandon_on_destroy = false`.** The connection's
  `deletion_policy` was left unset and recorded as null on 6.x. The module
  now sets `"DELETE"` explicitly. On refresh, 8.x fills an unset policy with
  `"DELETE"` (or with the provider-level `deletion_policy`, if you set one),
  so the plan may show no change, or a one-time in-place update to
  `"DELETE"` on `google_service_networking_connection.psa`. Either way it
  changes no behavior: "DELETE" is what an unset policy meant on 6.x. This
  path was not run live.
- **Provider-level `deletion_policy`.** Provider 8.x adds a `deletion_policy`
  argument to the `google` provider block, which sets a default for resources
  that support it. The module always sets `deletion_policy` on the Private
  Services Access connection (`"ABANDON"` or `"DELETE"`, from
  `psa_connection_abandon_on_destroy`), so after a normal apply a
  provider-level value such as `"PREVENT"` does not apply to that resource.
  One exception during the upgrade: if state from 6.x has no policy (the
  `psa_connection_abandon_on_destroy = false` case), a refresh on 8.x fills
  it from the provider-level value. A `-refresh-only` apply can then store
  `"PREVENT"`, and destroy is refused until a normal apply records
  `"DELETE"`.

### Rolling back

Provider 8.x writes some resources at a newer state schema version than 6.x
can read. For example, `google_storage_bucket` moved from schema version 3
(6.50.0) to 4 (8.7.0), and module-managed buckets are upgraded on the
first refresh. After 8.x writes state (any apply, even one that plans no
changes, including `-refresh-only`, or a standalone `terraform refresh`),
you cannot roll back by reverting the
provider constraint alone: 6.x refuses state that a newer provider wrote.

Before 8.x writes state:

1. Back up the state, for example with `terraform state pull >
   pre-google-8.tfstate` or a versioned backend bucket. State contains
   credentials, such as the database password and the HMAC secret, so keep
   the backup in encrypted storage with restricted access.
2. Until then, rolling back only means reverting the module version and the
   lock file.

After 8.x writes state, rolling back means restoring the backup:

1. Stop every other writer to the state, such as CI pipelines.
2. Keep a copy of the current state before you replace it.
3. Restore the backup together with the matching module version, provider
   constraints, and lock file.
4. Run `terraform plan`, review how it reconciles infrastructure changes made
   since the backup, and apply only that reviewed plan.

Not verified: a `psa_connection_abandon_on_destroy = false` deployment
upgraded from 6.x state, turning `gke_enable_private_nodes` off on 8.x,
`REMOVE_PEERING` (the module does not use it yet), and any API-side default
that Google may add for existing resources after the upgrade.

## Moving from KEDA chart 2.20.1 to 2.21.0

The default `keda_chart_version` (root module and `modules/controllers`) moved
from `2.20.1` to `2.21.0`
([KEDA v2.21.0](https://github.com/kedacore/keda/releases/tag/v2.21.0)). Check
these points before you apply:

- **Security fix.** `2.21.0` is the first KEDA release with the fix for the
  critical CVE-2026-77524
  ([GHSA-637c-6jxx-4rwm](https://github.com/advisories/GHSA-637c-6jxx-4rwm)):
  a namespace admin can escalate to cluster admin through a
  `TriggerAuthentication`. Every earlier release, including `2.20.1`, is
  affected. The module's own `TriggerAuthentication` does not need to use the
  affected modes for a cluster to be exposed, so if you pin an older
  `keda_chart_version`, or run your own KEDA with `install_keda = false`,
  move that install to `2.21.0` or later.
- **KEDA's three breaking changes do not apply to the module's own
  configuration.** (1) Service-account-token audiences are now enforced, which
  affects Vault Kubernetes authentication and `boundServiceAccountToken` in a
  `TriggerAuthentication`; the module's `n8n-redis-auth` `TriggerAuthentication`
  uses only `secretTargetRef`. (2) The Azure Pipelines scaler counts in-flight
  jobs by default and (3) the Temporal scaler dropped three deprecated
  settings; the module uses neither scaler. If you add your own
  `ScaledObject`, `ScaledJob`, or `TriggerAuthentication` to the same KEDA
  install, review KEDA's [2.20 to 2.21 migration guide](https://keda.sh/docs/2.21/migration/#upgrading-from-keda-220-to-221).
- **Kubernetes window.** KEDA 2.21 is tested on Kubernetes v1.34 to v1.36
  (2.20: v1.33 to v1.35; as of this writing, `https://keda.sh/docs/2.21/operate/cluster/#kubernetes-compatibility`
  still lists that range). On 2026-10-13, GKE's `REGULAR` channel offered
  1.34.11-1.36.4 and `STABLE` offered 1.34.9-1.35.6
  (`gcloud container get-server-config --region=us-east4 --format='yaml(channels)'`; versions differ by location), both
  inside that window. The chart's `kubeVersion: '>=v1.23.0-0'`
  (`helm show chart kedacore/keda --version 2.21.0`) only gates whether Helm
  lets `helm install`/`helm upgrade` proceed against the cluster's reported
  Kubernetes version; it is not a tested or supported minimum. A cluster on
  1.23 through 1.33 (for example on the `EXTENDED` channel) passes that Helm
  gate but falls outside the Kubernetes versions KEDA 2.21 actually tests.
  The window also has an upper end. GKE's
  [release schedule](https://cloud.google.com/kubernetes-engine/docs/release-schedule)
  (checked 2026-10-29) lists 1.37 as available on the `RAPID` channel since
  2026-09-02 and on the `REGULAR` channel since 2026-10-22, after the
  2026-10-13 snapshot above, and no KEDA release lists 1.37 as tested yet. Check your cluster's version
  (`kubectl version`) against KEDA's tested window before you apply.
- **`ScaledObject` health moves to a new condition.** The jump from `2.20.1`
  also picks up KEDA
  [2.20.2](https://github.com/kedacore/keda/releases/tag/v2.20.2), which
  reports HPA health in a dedicated `HPAActive` condition. A transient HPA
  metric gap no longer flips `Ready` to `False`, so `Ready=True` alone no
  longer shows that the HPA is healthy. `tests/scripts/smoke-test.sh` now
  also reads `HPAActive` and warns when it is not `True` (expected while KEDA
  has scaled the workers to zero or the `ScaledObject` is paused); on KEDA
  older than 2.20.2, which does not set the condition, it relies on `Ready`.
- **CRDs are upgraded with the release.** The chart renders its CRDs from
  templates (`crds.install: true`), so the Helm upgrade updates them, unlike a
  chart that ships CRDs in `crds/`.
- **The KEDA pods roll once.** The release is `atomic`, so if the upgrade
  fails, Helm attempts to roll back to the previous release revision (the
  version you ran before, `2.20.1` if you used the old default). The rollback
  can itself fail, and when the previous version predates `2.21.0` it puts
  back a release without the security fix above, so fix forward to `2.21.0`
  rather than staying on the rolled-back version.

## Moving from chart 1.15.0 to 1.16.0

The default `n8n_chart_version` moved from `1.15.0` to `1.16.0`
([n8n-hosting v1.16.0](https://github.com/n8n-io/n8n-hosting/releases/tag/v1.16.0)).
Check these points before you apply:

- **The n8n image moves with the chart if it is not pinned.** The chart's
  `appVersion` is n8n `2.43.5` (was `2.42.4`), so a caller with
  `n8n_image_tag = null` moves from `2.42.4` to `2.43.5`. The n8n release
  notes for `2.43.0` through `2.43.5` list no breaking changes. Pin
  `n8n_image_tag` first to take the chart without the application bump.
- **Pods roll once.** `templates/deployment-main.yaml` and
  `templates/deployment-worker.yaml` both changed (shared helpers for pod
  and container `securityContext` and for the task-runner sidecar), and the
  chart's labels and `checksum/config` annotation change with every bump
  regardless, so every main, worker, and webhook-processor pod is replaced
  on the upgrade apply.
- **Multi-main guard: this module's existing configuration already
  satisfies it.** The chart now fails to render `replicaCount` or
  `hpa.main.maxReplicas` above 1 without `multiMain.enabled = true`, and
  fails to render `multiMain.enabled = true` without
  `license.enabled = true` (n8n-hosting#229). This module has always
  derived `multiMain.enabled` from the same effective main-replica count
  it uses for `replicaCount` and `hpa.main.maxReplicas` (`n8n.tf`), and
  always sets `license.enabled = true` regardless of whether
  `n8n_license_key` is set, so none of this module's topology
  combinations can trip either guard. No module change was needed;
  `tests/scripts/check-n8n-chart.sh` adds a negative-fixture render
  proving the guard exists and trips on the combinations this module
  never produces.
- **The main `PodDisruptionBudget` no longer renders at one main replica.**
  Previously the chart rendered a PDB with `minAvailable: 0` for a
  single-main deployment (permissive, since evicting the sole main is
  allowed); the chart now renders **no PDB object at all** unless main
  exceeds one replica, counting both `replicaCount`/`multiMain.replicas`
  and `hpa.main.minReplicas` (n8n-hosting#228). On chart 2.0 the module no
  longer sets a `pdb` value at all (see "Main PodDisruptionBudget follows
  the chart" above); on 1.16.0 the module still set `pdb.enabled = true`
  and derived `minAvailable` from `local.n8n_main_pdb_min_available` (0 for
  single-main, 1 otherwise). Only the chart's rendering decision changed on
  this bump. After this upgrade, `kubectl get pdb -n <namespace>` on a
  single-main deployment returns no `n8n-main` PDB at all, not one with
  `minAvailable: 0`.
  `tests/scripts/check-n8n-chart.sh`'s single-main fixture was updated to
  assert the PDB's absence in that topology instead of its `minAvailable`
  value (it always renders the one pinned chart).
  `tests/scripts/smoke-test.sh` checks a live deployment, whose
  `n8n_chart_version` a caller can override below `1.16.0`, so it reads
  the chart actually deployed (the main Deployment's `helm.sh/chart`
  label) and only expects the PDB's absence on `1.16.0` or newer, falling
  back to the `minAvailable: 0` assertion on an older pin. If the label
  cannot be parsed, it accepts either shape (no PDB, or `minAvailable: 0`)
  and still fails on a more restrictive budget. The multi-main
  case (main replicas above one) is unaffected on every chart version and
  still renders a PDB with `minAvailable: 1`.
- **New module-owned budgets for webhook processors and workers.** This
  release also adds `n8n_webhook_pdb_enabled` and `n8n_worker_pdb_enabled`
  (both default `true`). The next apply creates two
  `kubernetes_pod_disruption_budget_v1` resources, whether or not you change
  `n8n_chart_version`. Before you apply, run
  `kubectl get pdb -n <namespace> -o yaml` and compare each budget's
  `spec.selector` with the labels of the webhook processor and worker pods.
  If a budget you already own selects those pods, set the matching input to
  `false` and keep your own budget: when two budgets select the same pod, the
  Eviction API rejects every eviction of it, so `kubectl drain` and cluster
  autoscaler scale-down fail, and GKE node-pool surge upgrades stall until
  GKE's one-hour drain timeout forces the eviction (blue-green upgrades use
  their own timeouts). A budget you own named
  `n8n-webhook-processor` or `n8n-worker` makes the apply fail with
  "already exists"; set the matching input to `false` in that case too.
  After the apply, `kubectl get pdb -n <namespace>` lists
  `n8n-webhook-processor` and `n8n-worker` (for each input left `true`),
  each with `MAX UNAVAILABLE` 1, next to `n8n-main` in multi-main. A listed
  budget is not proof of drain protection: at the default
  `n8n_worker_keda_min_replicas = 1` the worker budget still permits
  evicting the only worker, and `n8n_worker_pools` Deployments have no
  budget.
- **Task-runner sidecar liveness probe, on by default.** The sidecar now
  gets a liveness probe against the launcher's own `/healthz` endpoint on
  port 5680 (`taskRunners.probes.liveness`, n8n-hosting#223). The module sets
  neither `taskRunners.probes` nor `N8N_RUNNERS_LAUNCHER_HEALTH_CHECK_PORT`
  in `taskRunners.extraEnv`, so the chart's default (enabled, port 5680,
  path `/healthz`) applies unmodified to every worker's sidecar (main never
  carries the sidecar in this module's always-queue-mode setup). A busy
  task runner does not fail the probe; only an unresponsive launcher does,
  which the launcher's own supervision already restarts independently.
- **No change to worker-only task-runner capacity accounting.** The main
  Deployment's task-runner conditional (`n8n.mainTaskRunnersEnabled`,
  n8n-hosting#179) is unchanged, so `local.n8n_chart_has_worker_only_runners`
  (`capacity.tf`) now also covers `1.16.0`.
- **New chart values the module does not use.** `editor.url` (would set
  `N8N_EDITOR_BASE_URL` directly; the module keeps emitting that variable
  itself through `config.extraEnv` and leaves `editor.url`/`ingress.enabled`/
  `webhook.url` all unset, so the chart's own value for that name stays
  empty and never collides with the module's entry), per-role
  `podSecurityContext`/`containerSecurityContext` overrides, `hostAliases`,
  `image.digest`/`taskRunners.image.digest`, and `persistence.annotations`
  (n8n-hosting#243, #236, #167, #240) are new; the module sets none of them.
  On chart 2.0, the module does set `editor.url`/`webhook.url` (see "Moving
  from chart 1.x to 2.0" above).

## Moving from chart 1.14.0 to 1.15.0

The default `n8n_chart_version` moved from `1.14.0` to `1.15.0`
([n8n-hosting v1.15.0](https://github.com/n8n-io/n8n-hosting/releases/tag/v1.15.0)).
Check these points before you apply:

- **The n8n image moves with the chart if it is not pinned.** The chart's
  `appVersion` is n8n `2.42.4` (was `2.41.4`), so a caller with
  `n8n_image_tag = null` moves from `2.41.4` to `2.42.4`. The n8n release
  notes for `2.42.0` through `2.42.4` list no breaking changes. Pin
  `n8n_image_tag` first to take the chart without the application bump.
- **Pods roll once.** The chart's labels and `checksum/config` annotation
  change with the new chart, so every main, worker, and webhook-processor
  pod is replaced on the upgrade apply, as on any chart bump.
- **Database TLS with a CA bundle: the variable is now owned by the chart.**
  The chart now renders `DB_POSTGRESDB_SSL_ENABLED` from
  `database.ssl.enabled` (n8n-hosting#175); `1.14.0` rendered
  `DB_POSTGRESDB_SSL`, which n8n does not read. The module sets
  `database.ssl.enabled` only when `db_postgresdb_ssl_ca_pem` is set with
  `db_postgresdb_ssl_reject_unauthorized = true`. In that case, on the
  upstream chart repository at a released `1.15.0` or newer, the module no
  longer adds its own `DB_POSTGRESDB_SSL_ENABLED` entry, so each pod carries
  it once (value `"true"`, from the chart's ConfigMap) instead of twice.
  Without a CA the module's entry is unchanged. With a CA, the module keeps
  its own entry in three cases, for different reasons:
  - **An upstream chart below `1.15.0`.** These charts render
    `DB_POSTGRESDB_SSL` instead, so the module's entry is the only
    `DB_POSTGRESDB_SSL_ENABLED` on each pod.
  - **A prerelease tag (e.g. `1.15.0-rc.1`).** A prerelease may be built
    from a branch that predates n8n-hosting#175, so the module cannot tell
    from the version which name the chart renders.
  - **A custom `n8n_chart_repository`.** The module cannot check what a
    mirrored chart renders.

  In the last two cases, a chart that does render the name gives each pod a
  second entry with the same value, which does not change n8n's effective
  TLS configuration. None of the three is a guard against a TLS downgrade:
  the module still passes the CA as `database.ssl.ca`, which the upstream
  charts render as `DB_POSTGRESDB_SSL_CA`, and n8n builds TLS options from a
  non-empty CA whether or not `DB_POSTGRESDB_SSL_ENABLED` is set. Build
  metadata (e.g. `1.15.0+build.5`) is not a prerelease and still counts as
  the release.
- **No replica, KEDA, or task-runner changes.** No `templates/deployment-*.yaml`
  changed between `1.14.0` and `1.15.0`, so
  `local.n8n_chart_has_worker_only_runners` (`capacity.tf`) now also covers
  `1.15.0`.
- **New chart values the module does not use.** `extraObjects`
  (n8n-hosting#219) and `database.ssl.existingSecret` (n8n-hosting#222) are
  new; the module sets neither.

## Moving from chart 1.13.0 to 1.14.0

The default `n8n_chart_version` moved from `1.13.0` to `1.14.0`
([n8n-hosting v1.14.0](https://github.com/n8n-io/n8n-hosting/releases/tag/v1.14.0)).
Check these points before you apply:

- **Pin the n8n version first if it is not already pinned.** With
  `n8n_image_tag = null`, the app moves with the chart's `appVersion`, from
  n8n `2.40.5` to `2.41.4`. n8n `2.41.0` through `2.41.4` list no breaking
  changes. Every n8n pod rolls once on the apply, because the image and the
  env list change.
- **n8n 2.0 or newer is required.** The chart no longer renders
  `N8N_AVAILABLE_BINARY_DATA_MODES`
  ([n8n-hosting#185](https://github.com/n8n-io/n8n-hosting/pull/185)), and
  the module stops sending `s3.storage.availableModes`. n8n 2.x ignores the
  variable, but n8n 1.x reads it and defaults to `filesystem` only, so a 1.x
  image would silently store binary data on each pod's own disk instead of
  the GCS bucket. This module does not support n8n 1.x. If you pin
  `n8n_image_tag` to a 1.x release, upgrade n8n to 2.x first (see the
  [n8n 2.0 migration guide](https://docs.n8n.io/2-0-breaking-changes/)).
- **`WEBHOOK_URL` is no longer sent to current images.** n8n `2.30.0`
  introduced `N8N_WEBHOOK_URL` and logs a deprecation warning while
  `WEBHOOK_URL` is set. The module now sends only `N8N_WEBHOOK_URL` when the
  image tags prove n8n `2.30.0` or newer, and keeps sending both names
  otherwise. See [Webhook URL](#webhook-url) for the exact rule.
- **Both deprecated names are now rejected with a deprecation error.**
  `n8n_extra_env`, `n8n_worker_extra_env`, and `n8n_worker_pools[*].extra_env`
  already rejected `N8N_AVAILABLE_BINARY_DATA_MODES` and `WEBHOOK_URL` as
  module-managed names. They now reject both through
  `local.n8n_deprecated_env_names`, with an error that says to remove the
  entry. No configuration that was accepted before is rejected now.
- **The chart's own webhook key changed name.** The chart's ConfigMap emits
  `N8N_WEBHOOK_URL` instead of `WEBHOOK_URL`
  ([n8n-hosting#184](https://github.com/n8n-io/n8n-hosting/pull/184), not in
  the upstream release notes). This has no effect here: the chart only emits
  it from its own `webhook.url` or `ingress` values, and the module sets
  neither.
- The worker, KEDA, and task-runner templates did not change, so
  `local.n8n_chart_has_worker_only_runners` (`capacity.tf`) now also covers
  `1.14.0`.

## GKE Dataplane V2 requires cluster replacement

**Breaking default, minor release only:** module-managed GKE now sets
`datapath_provider = "ADVANCED_DATAPATH"` (Dataplane V2). With the Google
provider (`datapath_provider` is `ForceNew` in both 6.x and 8.x), changing an existing cluster from `LEGACY_DATAPATH` forces cluster
replacement, not an in-place network upgrade. This default is intentional;
there is no module input to retain the legacy datapath on the managed path.
Clusters already using Dataplane V2 and customer-managed clusters
(`create_gke = false`) do not need replacement for this setting.

A replacement interrupts all workloads on that cluster, including the n8n
editor, API, webhooks, workers, and scheduled triggers. It also removes
cluster-local objects, including caller-managed Secrets and ConfigMaps. A
`terraform state mv` cannot avoid replacement: the resource address is not
the cause. Reverting the module version after deleting the old cluster does
not restore it.

Before upgrading an existing deployment:

1. Back up Terraform state, the n8n encryption key, the database, and any
   caller-managed Kubernetes objects or persistent data. Keep these backups
   secure and test recovery in a disposable environment.
2. Run `terraform plan` with the new module version. Inspect the cluster's
   `datapath_provider` diff and every replacement or deletion. Stop if the
   plan proposes replacing the VPC, Cloud SQL, Memorystore, or GCS resources
   you intend to retain. Do not use a full-stack destroy to migrate GKE.
3. Choose and rehearse a migration: provision a separate Dataplane V2 cluster
   and use the customer-managed-cluster contract, or accept a maintenance
   window for replacement. Do not run two independent n8n installations
   against the same live database and queue during a cutover.
4. For replacement, pause new executions and webhook traffic, then let queued
   and active jobs finish. While the old module version is still selected,
   apply `gke_deletion_protection = false` as a separate, reviewed change.
   Confirm this plan only removes cluster deletion protection. The default
   protection otherwise blocks deletion; do not disable database protection
   or set `gcs_force_destroy` for a cluster migration.
5. Follow the rehearsed cluster and workload migration procedure. Remove old
   Ingress resources while their controller still runs so load balancer
   cleanup can complete. Kubernetes, Helm, and kubectl providers depend on
   the cluster endpoint and CA, so do not assume one full-module apply can
   replace the cluster and reconcile all workloads. Reinitialize their
   connections to the new cluster and restore caller-managed objects before
   starting n8n.
6. Verify database and binary-storage access, credential decryption, worker
   execution, DNS/TLS, and every ingress route before resuming traffic.
   Restore `gke_deletion_protection = true` and confirm a final plan has no
   unexpected changes.

See [manual verification, item 13](./manual-verification-checklist.md#13-gke-dataplane-v2-migration)
for the required rehearsal evidence. No live cluster migration has been
validated by the mocked test suite.

## Resource-address changes

### Cloud DNS record: `count` to `for_each`

`n8n_additional_domains` (section 20.2) moved the canonical Cloud DNS A-record
(`google_dns_record_set.n8n`) from `count = var.cloud_dns_zone_name != null ? 1
: 0` to `for_each` keyed by hostname, so the canonical record keeps a stable
per-hostname address as aliases are added or removed. An existing deployment
that already applied with `cloud_dns_zone_name` set needs one manual move
before the next `apply`, or Terraform plans to destroy and re-create the
record:

```bash
terraform state mv \
  'module.n8n.google_dns_record_set.n8n[0]' \
  'module.n8n.google_dns_record_set.n8n["<your n8n_fqdn value>"]'
```

Substitute your module's local name if you call it something other than
`n8n`, and your actual `n8n_fqdn` value for the map key. Run `terraform plan`
afterward and confirm no DNS record changes are proposed. No other resource
addresses changed in this release.

## Topology transitions (single-main and multi-main)

Section 3 derives the initial main-pod count, once, from whichever scaler owns
it: `n8n_main_hpa_min_replicas` when `n8n_main_hpa_enabled = true` (the
default), otherwise `n8n_main_fixed_replicas`. A selected count of `1` is
**single-main** by default; any larger count keeps the module's **multi-main**
default. `n8n_main_leader_election_enabled` can override election independently:
`null` preserves this inference, `true` enables election even at one replica,
and `false` is rejected above one selected replica. At a selected count of one,
`Recreate` and the managed HPA maximum of 1 remain in effect regardless of
election mode; the chart renders no main PodDisruptionBudget at one replica.

Chart `1.10.1` rejects `multiMain.enabled = true` below two replicas. During
staging, that chart setting stays false and the module injects the literal
`N8N_MULTI_MAIN_SETUP_ENABLED=true` through `config.extraEnv` instead. That
list reaches main, worker, and webhook containers, so all three roles roll and
receive the flag. Verify non-main role health too. Above one replica, the module
removes this staging entry and uses the chart's normal main-only ConfigMap
reference. No chart validation is bypassed. Runtime election with one replica
and the supplied license must still be verified in the rehearsal.

### Moving to single-main

Set `n8n_main_hpa_min_replicas = 1` (HPA-owned) or `n8n_main_fixed_replicas =
1` (HPA disabled), with `n8n_main_leader_election_enabled = null`, then review
and apply the plan during a quiet maintenance window. This:

- Requires an n8n Enterprise license edition that supports single-main; it
  does not by itself grant External Secrets, log streaming, the custom
  package registry, or object-storage entitlements.
- Disables `multiMain`, clamps the main HPA's effective maximum to 1
  regardless of a higher configured `n8n_main_hpa_max_replicas`, and switches
  the main Deployment's rollout `strategy` to `Recreate`; the chart itself
  renders no main PodDisruptionBudget at one replica.
- Interrupts the editor, REST API, and scheduled triggers during any
  maintenance or rollout, since there is exactly one main pod and `Recreate`
  tears it down before starting the replacement. `Recreate` does not
  guarantee at-most-one execution after a manual pod deletion, node failure,
  or network partition either.
- A caller-owned main scaler (`n8n_main_hpa_enabled = false`) must not exceed
  one main while intentionally running single-main; only raise the fixed
  count when deliberately switching back to multi-main.

### Returning to multi-main

**Use two separate applies.** Raising replicas and enabling election in the
same apply can scale the old election-disabled ReplicaSet before replacing it.
Live testing observed two old single mains running concurrently and a new main
reporting three instances claiming leadership. Final-state health checks do
not detect this transition hazard. Setting `Recreate` alone does not order a
simultaneous replica increase against replacement.

Confirm the license supports multi-main, keep
`n8n_license_detach_floating_on_shutdown = false`, and rehearse the procedure
in a disposable environment first. Pause schedules, triggers, and new
submissions; let queued and active executions finish before starting. Keep the
same scaling owner throughout both stages and prevent any caller-owned scaler
from changing replicas. Pin application and runner images so this is not also
an image upgrade. Use an explicitly verified Kubernetes context and namespace
for every inspection.

1. **Enable election without increasing replicas.** Set these arguments on
   your existing module call for a managed HPA:

   ```hcl
   n8n_main_hpa_enabled             = true
   n8n_main_hpa_min_replicas        = 1
   n8n_main_leader_election_enabled = true
   ```

   For fixed replicas, keep `n8n_main_hpa_enabled = false` and
   `n8n_main_fixed_replicas = 1` instead. These are module arguments; an example
   root must explicitly forward the new input before it can be set in that
   example's `terraform.tfvars`.

   Review the plan: election changes, but the main replica count remains one,
   strategy remains `Recreate`, the chart still renders no main PDB, and a managed main HPA
   remains min/max 1/1 even if its configured maximum is higher. Apply only
   this stage. Expect editor/API downtime; the environment changes also roll
   workers and webhook processors.

2. **Verify the intermediate state before proceeding.** Observe the rollout
   from before the apply. Confirm the old main process exits before its
   replacement starts, no election-disabled main remains (including terminating
   pods), and exactly one replacement main is Ready with
   `N8N_MULTI_MAIN_SETUP_ENABLED=true` in its running environment. Confirm
   license validity, election/leadership health, worker and webhook recovery,
   and successful queue execution. A plan with the stage-one settings must
   converge. Do not infer these facts solely from Helm values or exit status.

3. **Increase replicas in a separately reviewed apply.** Keep
   `n8n_main_leader_election_enabled = true` and raise the selected minimum or
   fixed count to two or more. This restores the chart-default main rollout
   strategy and the chart's `minAvailable: 1` PDB floor; a managed HPA uses its configured maximum again.
   Confirm all surviving and newly started mains have election enabled, one
   leader is active, HTTPS and queue execution work, and the final plan has no
   unexpected changes before resuming production work.

The nullable default preserves compatibility; it does **not** enforce this
sequence. Terraform does not verify the previous pods' runtime state across
applies. Do not skip the intermediate verification, disable election while
scaling up, or use a stale plan from another stage. If either stage fails or
Helm rolls back, keep work paused, inspect the actual pod and election state,
and review a new recovery plan rather than automatically applying stage two.
Prefer recovery toward the verified election-enabled one-replica state, not the
original election-disabled revision. Rollback can also remove ConfigMap keys
still referenced by multi-main pods and prevent them from restarting; it is
not automatically safe or availability-preserving.

During stage three, expect Kubernetes to scale the *previous* ReplicaSet (the
stage-one template) to the new count first and then replace it with the new
template. Live testing observed this on both ownership paths. It is harmless
only because stage one already made that template election-enabled; it is the
same mechanism that made the one-step conversion unsafe.

On n8n 2.38.7, the main that takes over leadership at stage three logs
`EntityMetadataNotFoundError: No metadata for "Agent" was found` from
`AgentTaskService.reconnectAll`. The process keeps running and scheduling
continues, but treat it as an application issue to report upstream (it occurs
with the default module set: Instance AI enabled, Agents disabled). Do not
change `N8N_ENABLED_MODULES`/`N8N_DISABLED_MODULES` as an untested workaround.

The configuration and render tests cover these states, not transition timing
or duplicate scheduling. Live runs of the idle procedure passed on both
ownership paths; the active-schedule regression remains incomplete because of
the error above. See
[manual verification, item 2](./manual-verification-checklist.md#2-return-to-multi-main).

## Replica-floor reset on every Helm upgrade

This is existing chart behavior, not new in this release, but it interacts
directly with the topology transitions above: the module always renders an
unconditional `replicaCount` (the effective HPA minimum, or the fixed count)
for the main and webhook-processor Deployments, regardless of how many
replicas an HPA has actually scaled them to at apply time. Every `terraform
apply` that triggers a Helm upgrade of the n8n release resets main and
webhook-processor replicas back down to that floor, even if the HPA had
previously scaled them higher. An operator relying on HPA-scaled headroom
should not be surprised to see those two counts drop back to the configured
minimum immediately after any `apply` that touches the Helm release.

### Workers on chart 1.13.0 and later

Chart `1.13.0` ([n8n-hosting#201](https://github.com/n8n-io/n8n-hosting/pull/201))
stops rendering the **worker** Deployment's `replicas` field whenever
`keda.enabled` is on with triggers, which is this module's default
(`n8n_worker_keda_enabled = true`). From that chart on, a Helm upgrade no
longer touches the worker count at all: KEDA owns it, and
`n8n_worker_keda_min_replicas` is the floor KEDA enforces rather than a value
the chart re-stamps. The main and webhook-processor behavior above is
unchanged, because the chart only defers to an autoscaler it can see through
its own `hpa.*`/`keda.*` switches, and this module scales the webhook
processor with an external `HorizontalPodAutoscaler` (`scaling.tf`) instead.

**One-time effect on an existing release moved from chart `<= 1.12.0` to
`1.13.0` or later.** This only matters for a stack already applied from an
earlier commit of this unreleased module; a fresh apply is not affected.

- Helm removes the `replicas` field it used to manage, and Kubernetes resets
  the worker Deployment to `1` replica, whatever the configured floor.
- The HPA that KEDA manages behind the `ScaledObject` raises it back, on that
  controller's own schedule. It restores `n8n_worker_keda_min_replicas`, not
  the count running before the upgrade. KEDA scales higher only when the
  queue needs it.
- Surplus worker pods stop gracefully, but n8n itself waits only
  `N8N_GRACEFUL_SHUTDOWN_TIMEOUT` (the chart's `redis.worker.timeout`, 30
  seconds by default, overridable via `n8n_graceful_shutdown_timeout`).
  Setting the value through `n8n_extra_env`, `n8n_worker_extra_env`, or a
  worker pool's `extra_env` is rejected at plan time: the chart always
  renders it on every n8n container, and `extraEnv` is appended after it, so
  a second entry with the same name would silently replace the chart's
  value. The pod is also bounded by `n8n_termination_grace_period`: the
  timeout plus `n8n_prestop_sleep` must stay below it. An explicit
  `n8n_graceful_shutdown_timeout` that does not fit fails validation. With
  the input unset, a chart default that does not fit only raises the
  `graceful_shutdown_fits_grace_period` plan-time warning. An execution
  still running after the timeout can be interrupted.
- Raising `n8n_worker_keda_min_replicas` first does not help. Upgrade in a
  low-traffic window and let running work drain first.

Later applies on the new chart have no such effect.

### Pausing worker autoscaling

Pause needs chart `1.13.0` or newer: charts before `1.12.0` ignore the key
entirely, and `1.12.0` reads it but still sets the worker replica count on
every Helm upgrade, so a later apply while paused overrides the held count.
`n8n_chart_version`'s own major-2 floor (see "Moving from chart 1.x to 2.0"
above) puts every chart this module accepts well past `1.13.0`, so that
floor cannot be missed by any valid configuration any more; the module no
longer carries a plan-time check for it. Only the default worker Deployment
is paused: `n8n_worker_pools` pools keep scaling on their own
`ScaledObject`s.

`n8n_worker_keda_pause = true` maps to the chart's `keda.worker.pause` and
annotates the worker `ScaledObject` with `autoscaling.keda.sh/paused=true`, so
KEDA stops reconciling and the workers hold their current count. Add
`n8n_worker_keda_paused_replica_count` to hold a specific count instead;
`0` scales the workers to zero while new jobs wait in Redis, for a
maintenance window or ahead of a database migration. Scaling to zero does
not wait for running executions: each worker gets only n8n's graceful
shutdown window (`N8N_GRACEFUL_SHUTDOWN_TIMEOUT`, 30 seconds by default,
overridable via `n8n_graceful_shutdown_timeout`) before it stops. So stop
new submissions and let active executions finish first, then pause at `0`,
migrate, and unpause. Anything still running when the workers stop can be
interrupted.
Setting `n8n_worker_keda_pause` back to `false` clears both annotations and
KEDA scales to the queue depth again on its next poll. The count is ignored
by the chart unless `pause` is true, and the module warns about that
combination at plan time. Webhook processors have no pause input: the module
scales them with its own HPA, not a chart `ScaledObject`, so the chart's
`keda.webhookProcessor.pause` has nothing to act on here. The same two
inputs exist under the same names in terraform-aws-n8n and
terraform-azurerm-n8n.

## Main pods lose the task-runner sidecar (chart 1.12.0 and later)

n8n-hosting [#179](https://github.com/n8n-io/n8n-hosting/pull/179), shipped
in chart `1.12.0` and unchanged through `1.16.0`, renders the task-runner
sidecar, its env, and the launcher ConfigMap mount on the main Deployment
only in standalone mode (`taskRunners.enabled && !queueMode.enabled`). This
module always runs queue mode, where n8n offloads manual executions to
workers and starts no runner broker on main, so from chart `1.12.0` on only
worker pods carry the `task-runner` container. Effects on an existing
deployment moving from `1.11.0` (this bump skips `1.12.0`, so a `1.11.0`
deployment takes both releases at once):

- Main pods roll once on the upgrade apply to drop the container (the same
  rollout that moves them to the new image); nothing to do.
- `n8n_task_runner_cpu_*`/`n8n_task_runner_memory_*`,
  `n8n_task_runner_custom_config`, and `n8n_task_runner_timeout` now apply
  to worker pods only, **while the pinned chart is one this module has
  verified carries the fix**: its own OCI repository
  (`oci://ghcr.io/n8n-io/n8n-helm-chart`) at version `1.12.0`, `1.13.0`, `1.14.0`, `1.15.0`, or `1.16.0`
  exactly (`local.n8n_chart_has_worker_only_runners` in `capacity.tf`). Any
  other `n8n_chart_version` (a private mirror, a preview build such as
  `examples/worker-pools`' `1.11.0-preview.workerpools.1`, which predates
  #179, or a future/older numbered release) keeps the conservative
  main-sidecar allowance in the capacity estimate, since the module has no
  way to see what an arbitrary pin's templates actually render.
- `tests/scripts/smoke-test.sh` checks the sidecar on a worker pod and
  reports one on main as a warning.

## License Secret delivery

Section 9 moved a directly supplied `n8n_license_key` from a literal
`license.activationKey` Helm value into a dedicated module-managed
`kubernetes_secret.n8n_license`, read via `license.existingSecret`. Callers
already using `n8n_license_key` or `n8n_license_key_secret_ref` need no
tfvars change; only the rendered Helm values differ (no literal license key
ever appears in them after this release). No license Secret is created, or
duplicated, when `n8n_license_key_secret_ref` is set instead.

## Exact-key encryption recovery

Section 8 added `n8n_encryption_key` (sensitive), letting you supply a known
64-hexadecimal-character key instead of letting the module generate one, most
importantly to keep decrypting existing credentials after restoring or
cloning onto a module-managed Cloud SQL instance. It is mutually exclusive
with `existing_n8n_core_secret_name`. If you already back up the
`n8n_encryption_key` output (see
[README.md, Out of scope](../README.md#out-of-scope) and
[destroy-cleanup.md](./destroy-cleanup.md#prerequisites)), you can now feed
that saved value back in via `n8n_encryption_key` on a restore or clone,
rather than losing decryption for existing credentials. See
[Restored/cloned database encryption-key continuity](./customer-managed-infrastructure.md#restoredcloned-database-encryption-key-continuity)
for the full restore/clone contract.

## New environment variable reservations

`n8n_extra_env` (and, for one entry, `n8n_extra_volumes`/
`n8n_extra_volume_mounts`) can no longer set the following names, because a
dedicated input now owns them; a value you previously passed through the
escape hatch is silently dropped from the plan (it fails Terraform validation
instead) until you move it to the dedicated input.

| Previously usable via `n8n_extra_env` | Reserved unconditionally or only while... | Dedicated input | Default |
| --- | --- | --- | --- |
| `N8N_WEBHOOK_URL` | unconditionally | `n8n_webhook_url` | `https://<n8n_fqdn>` |
| `EXECUTIONS_DATA_SAVE_ON_SUCCESS` | unconditionally | `n8n_executions_data_save_on_success` | `all` |
| `EXECUTIONS_DATA_SAVE_ON_ERROR` | unconditionally | `n8n_executions_data_save_on_error` | `all` |
| `EXECUTIONS_DATA_SAVE_ON_PROGRESS` | unconditionally | `n8n_executions_data_save_on_progress` | `false` |
| `EXECUTIONS_DATA_SAVE_MANUAL_EXECUTIONS` | unconditionally | `n8n_executions_data_save_manual_executions` | `true` |
| `N8N_REDIS_KEY_PREFIX` | unconditionally | `redis_key_prefix` | `null` (n8n's own default) |
| `N8N_COMMUNITY_PACKAGES_REGISTRY` | unconditionally | `n8n_community_packages_registry` | `null` (n8n's own default) |
| `N8N_UNVERIFIED_PACKAGES_ENABLED` | unconditionally | `n8n_unverified_packages_enabled` | `null` (n8n's own default) |
| `N8N_COMPRESSION_NODE_MAX_DECOMPRESSED_SIZE_BYTES` | unconditionally | `n8n_compression_max_decompressed_size_bytes` | `null` (n8n's own default) |
| `N8N_COMPRESSION_NODE_MAX_ZIP_ENTRIES` | unconditionally | `n8n_compression_max_zip_entries` | `null` (n8n's own default) |
| `CREDENTIALS_OVERWRITE_DATA`, `CREDENTIALS_OVERWRITE_DATA_FILE` | only while `n8n_credentials_overwrite_secret_ref` is non-null | `n8n_credentials_overwrite_secret_ref` | `null` (escape hatch usable again once unset) |
| `N8N_GRACEFUL_SHUTDOWN_TIMEOUT` | unconditionally | `n8n_graceful_shutdown_timeout` | `null` (chart's own 30s default) |

`N8N_EDITOR_BASE_URL` was already reserved before this release, but the
module never actually set it; see
[Separate editor and webhook hosts](#separate-editor-and-webhook-hosts) below
for what changes now that it is set on every apply.

`db_ping_*`, `db_postgresdb_connection_timeout_ms` (section 4), and the
`n8n_queue_worker_*` settings (section 5) use the pre-existing `DB_*`/`QUEUE_*`
prefix reservations, already blocked before this release; no migration is
needed for those two families specifically.

## Reference-only configuration changes

Two new inputs pass a Kubernetes object *reference* through to the chart
without the module reading, hashing, or diffing its contents. Changing only
the referenced object's data, not the reference itself, gives Terraform
nothing to diff, so no automatic rollout happens:

- **`n8n_credentials_overwrite_secret_ref`** (section 11): after rotating the
  referenced Secret's data, manually restart all three n8n deployments. See
  [troubleshooting.md, Credential-overwrite Secret content changes need a manual restart](./troubleshooting.md#credential-overwrite-secret-content-changes-need-a-manual-restart).
- **`n8n_task_runner_custom_config`** (section 12): after changing the
  referenced ConfigMap's data, manually restart `n8n-main` and `n8n-worker`.
  See
  [troubleshooting.md, Task-runner custom launcher configuration needs a matching image and a manual restart](./troubleshooting.md#task-runner-custom-launcher-configuration-needs-a-matching-image-and-a-manual-restart).

## Corrected canonical URLs

### Separate editor and webhook hosts

Section 19 sets `N8N_EDITOR_BASE_URL=https://<n8n_fqdn>` on every n8n role.
This name was already reserved against `n8n_extra_env` before this release
but never actually set, leaving n8n to compute its own editor/OAuth base URL
internally. If you run a split-host deployment (a separate webhook host via
`n8n_webhook_url`) and any OAuth2 credential's redirect URI was registered
against n8n's previously self-computed URL rather than
`https://<n8n_fqdn>/rest/oauth2-credential/callback`, re-register that
redirect URI with the OAuth provider using `n8n_fqdn` as the callback host
before or immediately after this upgrade.

### Webhook URL

`n8n_webhook_url` (default `https://<n8n_fqdn>`) is emitted as
`N8N_WEBHOOK_URL`. The legacy `WEBHOOK_URL` gets the same value, so the two
can never drift apart, but only when the image may predate n8n `2.30.0`, the
first release that reads `N8N_WEBHOOK_URL`. Without `WEBHOOK_URL`, an older
image falls back to `http://<n8n_fqdn>:5678/` in every webhook URL, while a
current image only logs a deprecation warning when it is set. So the module
drops `WEBHOOK_URL` only when the tags prove the image is current
(`local.n8n_needs_legacy_webhook_url_env`):

- `n8n_image_tag` starts with a full `MAJOR.MINOR.PATCH` version of
  `2.30.0` or newer (for example `2.41.4` or `2.41.4-mypackages`). A tag
  such as `2.30.mypackages` has no numeric patch and proves nothing.
- `n8n_image_tag` is a custom image tag with no version, task runners are
  enabled, and `n8n_task_runner_image_tag` is `2.30.0` or newer.
- `n8n_image_tag` is null, on the default chart repository, at chart
  `1.12.0` or newer, whose `appVersion` is a concrete `2.39.6` or newer.

Floating tags (`stable`, `latest`), a null tag on a private chart mirror or
on a chart before `1.12.0`, and a custom image whose tags carry no version
still get `WEBHOOK_URL` and its warning. Pin a versioned `n8n_image_tag` to
remove it.
`n8n_webhook_url` also now validates as an `https://` base URL with no
embedded userinfo credentials, query string, or fragment; a previously
accepted value that violated any of those now fails `terraform plan`.

## Redis transitions

### Command-channel and Bull prefix isolation

Section 7 wires `redis_key_prefix` into n8n's command channel
(`N8N_REDIS_KEY_PREFIX`) in addition to the Bull queue-key prefix
(`redis.prefix`, already wired before this release). Both settings now always
move together. If you already set `redis_key_prefix` on a live deployment,
the next `apply` changes n8n's command-channel prefix for the first time;
treat it the same as any other prefix change, see
[Disruptive Redis transitions](./customer-managed-infrastructure.md#disruptive-redis-transitions):
drain the queue first, and let the Helm upgrade restart all three deployments
together rather than rolling them independently, since a partial rollout
would split main/worker communication across two command-channel namespaces.

### Opt-in Memorystore RDB persistence

Section 18 added `redis_persistence_enabled` (default `false`, opt-in) plus
`redis_rdb_snapshot_period`/`redis_rdb_snapshot_start_time`. Enabling this on
an existing module-managed instance is additive infrastructure, not a
migration hazard, but see
[post-deployment.md, Redis persistence and recovery](./post-deployment.md#redis-persistence-and-recovery)
before enabling it: it is Memorystore's own automatic last-snapshot recovery
on an unplanned restart, not a numbered backup-retention count, and can
reintroduce stale or duplicate queued jobs.

Setting `redis_persistence_enabled = false` explicitly configures
`persistence_mode = "DISABLED"`, including after RDB was enabled. It no longer
omits the provider's optional/computed block, which retained the previous
RDB setting. An instance still using RDB while this input is false will now
plan an update to disable it. Review this change before applying if you rely
on snapshot recovery. Snapshot schedule inputs are omitted while disabled;
reset them to their defaults to clear ignored-input warnings. To re-enable,
set the switch to true and review the desired schedule again.

### Memorystore maxmemory-policy now defaults to noeviction

`redis_maxmemory_policy` (default `"noeviction"`) now wires
`redis_configs["maxmemory-policy"]` into the module-managed Memorystore
instance. Memorystore's own unconfigured default is `volatile-lru`, which
evicts keys that carry a TTL once the instance is full. Bull's queued jobs
have no TTL, but its per-job lock keys do. Evicting a lock can cause Bull
to detect an active job as stalled. Because n8n sets `maxStalledCount: 0`,
the first detected stall fails the job instead of retrying it.
`noeviction` instead rejects writes once the instance is full, so the
failure shows up as a Redis error.

This is an in-place Memorystore configuration update. No instance restart
is required. It does change behavior at capacity: write errors appear
where evictions happened before. Before the next `apply`:

- Check the instance's current policy, for example with
  `gcloud redis instances describe <name> --region <region>
  --format='value(redisConfigs)'`. No `maxmemory-policy` in the output
  means the instance uses Memorystore's default, `volatile-lru`. If someone
  set `maxmemory-policy` outside Terraform, the next `apply` overwrites it.
  Set `redis_maxmemory_policy` to that value to keep it.
- Review the whole `redis_configs` change in the plan, not just
  `maxmemory-policy`. The provider sends only the configured map and does
  not merge in other keys set outside Terraform.
- Set `redis_maxmemory_policy = "volatile-lru"` to keep Memorystore's
  previous default.
- If you relied on eviction to stay under capacity, review the memory
  headroom (`redis_memory_size_gb`).

`volatile-lfu` and `allkeys-lfu` need Redis 4.0 or later. The module
rejects them at plan time when `redis_version = "REDIS_3_2"`.

Rolling back to a module version without `redis_maxmemory_policy` is also
an in-place update with no instance restart. Terraform removes the
`maxmemory-policy` key, and Memorystore immediately resets the policy to
its default, `volatile-lru`. The previous value does not stay in place.
This was observed on a BASIC tier instance running Redis 7.2.

## Sizing and observability additions

Sections 16 and 17 add an opt-in private Redis exporter
(`redis_exporter_enabled`) and Cloud SQL backup/log tuning
(`postgres_backup_retained_backups`,
`postgres_transaction_log_retention_days`, `postgres_query_logging_enabled`).
All default to their prior effective behavior (exporter off, backup/log
settings at the provider's existing defaults) and require no action on an
existing deployment; enabling the exporter adds fixed CPU/memory requests to
the managed GKE capacity guardrail (`capacity.tf`), so re-run `terraform plan`
to confirm your node pool still has headroom before enabling it on a
capacity-constrained cluster.

## Caller-owned ingress

If you run `create_ingress = false` with your own Ingress resource (see
[`examples/split-ingress`](../examples/split-ingress/)), no wiring in this
module changed the routes you already own. `n8n_additional_domains` and
`ingress_annotations` (sections 20.1-20.3) only affect the module-managed
Ingress; a caller-owned Ingress can still read the same effective hostname
list from the `n8n_ingress_hosts` output if useful, but nothing requires it
to.

## Terraform CLI floor raised to >= 1.13

**Breaking, every caller of the root module:** `required_version` is now
`>= 1.13` (was `>= 1.9`). The same release also raises the
`google`/`google-beta` provider constraints to `~> 8.0` (was `~> 6.0` in
0.1.0); see [Google provider floor raised to ~> 8.0](#google-provider-floor-raised-to--80).
The new opt-in `postgres_password_write_only` (see `cloudsql.tf` and the
"Cloud SQL PostgreSQL" section of `variables.tf`) needs `google` 6.23.0 or
later and Terraform 1.11: an `ephemeral = true` variable (`postgres_password_wo`)
needs Terraform 1.10's ephemeral-value support, feeding it into
`google_sql_user.n8n`'s `password_wo` argument needs 1.11's
write-only-argument support for managed resources, and
`google_sql_user.password_wo`/`password_wo_version` need `google` provider
`>= 6.23.0` (this also covers the GKE Secret Manager add-on's need for
6.1, see `CHANGELOG.md`). The CLI floor is 1.13 rather than 1.11 because
`terraform test` on 1.12 and older leaves about one provider process
running per `run` block until the command exits, which can exhaust CI
memory as the suites grow (n8n-io/terraform-google-n8n#30); 1.13.0 does not.
`google-beta` uses no write-only argument; it
moves only because the module keeps it in lockstep with `google`
(`docs/versioning.md`). Terraform parses these floors from this module's
HCL unconditionally, so they apply to every caller regardless of whether
`postgres_password_write_only` is set. The `modules/controllers` submodule
does not use either feature and keeps its own floors.

Upgrade the Terraform CLI and run `terraform init -upgrade` so the
`google`/`google-beta` providers resolve within the new range before
running `terraform plan` against this module version. Any CLI older than
1.13 fails at `terraform init` with "Unsupported Terraform Core version".
On a CLI older than 1.10, other commands such as `terraform validate` also
report the `ephemeral = true` argument as unsupported. If your root module
pins either Google provider below 8.0, widen that constraint first. No state
migration is required for the CLI floor change by itself: it does not change
any resource's planned attributes. `terraform init -upgrade` can also move other providers
in your root module, though, so review the lock file diff and the plan
before you apply.

**One-time no-op update on upgrade.** The first plan after you upgrade to
this module version shows one in-place update to `google_sql_user.n8n` with
no visible attribute changes, even with `postgres_password_write_only` left
at `false`. Terraform marks the new `password_wo` argument as sensitive
because it can carry `postgres_password_wo`, even when its value is `null`,
and records that marking in state. The apply makes no Cloud SQL API call
and does not change the password; the next plan shows no changes.
Downgrading to an earlier module version shows the reverse update once.

## Opt-in: `postgres_password_write_only`

New, fully opt-in (default `false`). Apart from the one-time no-op update
to `google_sql_user.n8n` described in the previous section, existing
callers see no plan diff.
Setting `postgres_password_write_only = true` (with
`create_postgres_instance = true`) writes the Cloud SQL user's password
through `google_sql_user.n8n`'s write-only `password_wo` argument instead of
generating one with `random_password.db_password` and storing it in plain
text in Terraform state. Feed the actual value through
`postgres_password_wo` and increment `postgres_password_wo_version`
whenever you rotate it; Terraform only re-applies a write-only value when
its version number changes. Empty or whitespace-only values are rejected.

`postgres_password_wo` is an `ephemeral` module variable, so this module
never writes the value to a plan or state file. That holds end to end only
if your root module passes an ephemeral value too, such as an ephemeral
input variable or an ephemeral resource that reads a Secret Manager secret
version. An ordinary root input variable is saved in your plan file, and an
ordinary data source stores the secret in your state. Ephemeral values are
not saved in a plan file either, so when you apply a saved plan, supply the
same value again.

Because the value never touches state, the module also cannot copy it into
the Kubernetes Secret it would otherwise manage (`kubernetes_secret.n8n_db`,
in `n8n.tf`): the `kubernetes` provider's write-only `data_wo` support
exists only on `kubernetes_secret_v1`, and this module still uses the
unversioned `kubernetes_secret` type for its other managed Secrets (see
`CHANGELOG.md`, Known limitations, on why). Enabling
`postgres_password_write_only` therefore also requires
`n8n_database_password_secret_ref`, under a name other than
`n8n-enterprise-db-secret`. That name belongs to `kubernetes_secret.n8n_db`,
which this mode deletes, so a validation rejects it. Populate that Secret
yourself, outside Terraform, with the same password you passed to `postgres_password_wo`,
for example synced from Google Secret Manager with External Secrets
Operator. The GKE Secret Manager add-on (`gke_secret_manager_addon_enabled`)
does not work for this: it mounts secrets as files and does not sync them
into a Kubernetes Secret. The module never reads that
Secret's value, so nothing checks the two stay in sync; a mismatch surfaces
as a PostgreSQL authentication failure on the next pod restart, not a
Terraform error. The `n8n_database_password` output is `null` on this path
for the same reason.

### Switching an existing deployment to the write-only password

On an existing deployment, one apply that sets
`postgres_password_write_only = true` does three things:

- It updates `google_sql_user.n8n` from `password` to `password_wo`. The
  provider sends this as a password change on the existing user, not a
  replacement.
- It destroys `random_password.db_password[0]` and
  `kubernetes_secret.n8n_db[0]`. Nothing orders this before or after the
  Helm update, and in a live test Terraform deleted the Secret about a
  minute before the pods moved to your Secret. During that window the
  running pods keep working, because they read the password when they
  started, but any new pod created from the old pod template fails with
  `CreateContainerConfigError`: for example a crash restart, a worker added
  by KEDA, or a main or webhook-processor pod added by its autoscaler.
- After the user update, it points the Helm release at the Secret named by
  `n8n_database_password_secret_ref` (`helm_release.n8n` depends on
  `google_sql_user.n8n`). The pod template changes, so the n8n pods roll
  during the same apply. The release uses `wait` and `atomic`, so if the
  new pods cannot start (for example, the Secret does not exist yet) Helm
  rolls the release back to the deleted `n8n-enterprise-db-secret`, but the
  Cloud SQL password change is not rolled back. Neither a Helm rollback
  nor restoring an older state file restores the database password.

To keep that window safe, switch when load is low. To stop KEDA from adding
default workers during the switch, set `n8n_worker_keda_pause = true` in a
separate apply first, and set it back to `false` after the switch. That
input pauses only the default worker Deployment, not `n8n_worker_pools`.
The default `n8n_chart_version`, `2.0.0`, is well past the `1.13.0` floor
pause needs (see "Pausing worker autoscaling" above); on an older,
unaccepted chart pin it would not apply at all.

To switch without a credential change during the switch, follow these steps:

1. Read the current password with
   `terraform output -raw n8n_database_password`. Create a new Secret in the
   n8n namespace with that value, under the name and key you will pass in
   `n8n_database_password_secret_ref`. Do not reuse
   `n8n-enterprise-db-secret`.
2. Set `postgres_password_write_only = true`,
   `n8n_database_password_secret_ref`, and `postgres_password_wo` to that
   same current password, then apply. The pods roll onto your Secret, and
   the database password does not change.
3. Rotate. Earlier state snapshots and saved plan files still hold the old
   `random_password` result, so the password is not out of state until you
   change it. Follow the rotation steps below.

### Rotating the write-only password

1. Set `postgres_password_wo` to the new password and increment
   `postgres_password_wo_version`, then apply. Terraform sends the new
   value only when the version changes.
2. Update the Secret named by `n8n_database_password_secret_ref` to the
   same value.
3. Restart the `n8n-main`, `n8n-worker`, and `n8n-webhook-processor`
   deployments (and any `n8n_worker_pools` deployments) so they read the
   new value.

PostgreSQL keeps sessions that are already open after a password change,
but new connections fail between step 1 and step 3. Do this in a
maintenance window, or keep the steps close together.

### Switching back to the generated password

Set `postgres_password_write_only = false` and remove
`postgres_password_wo` and `n8n_database_password_secret_ref` (on the
module-managed path, a leftover `n8n_database_password_secret_ref` is
ignored with a warning). The next apply generates a new
`random_password.db_password`, sends it as the user's password, creates
`kubernetes_secret.n8n_db` with it, and points the Helm release back at
that Secret, so the pods roll onto the new password in the same apply.
This is a rotation, and the new password is stored in state again.
`helm_release.n8n` depends on `google_sql_user.n8n`, so the pods roll only
after the database accepts the new password, but sessions that n8n opens
with the old password after that point fail until the rollout finishes.
Do this in a maintenance window.

Keep the Secret you managed until the rollout has finished and n8n is
healthy. If the apply fails after the user update (for example, the Helm
release times out and rolls back to your Secret), the database already has
the new generated password. The module has already written it to
`n8n-enterprise-db-secret` (the Helm release references that Secret, so
Terraform creates it first). Either fix the cause and apply again, or copy
the value from `n8n-enterprise-db-secret` into your Secret and restart the
n8n deployments. Delete
your Secret only after a successful apply.

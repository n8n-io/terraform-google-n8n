# ── Locals ────────────────────────────────────────────────────────────────────
# Shared values derived from inputs: input aliases, the common tag set every
# taggable resource merges in, and the deterministic S3 bucket name.

locals {
  # Aliases for inputs so the rest of the module can reference them uniformly.
  # Naming scheme: <friendly_name_prefix>-n8n<-suffix>, e.g. <prefix>-n8n-pg.
  name_prefix = "${var.friendly_name_prefix}-n8n"
  n8n_fqdn    = var.n8n_fqdn

  # One effective webhook base URL: explicit n8n_webhook_url, otherwise
  # https://<n8n_fqdn>. Passed to the chart as webhook.url (n8n.tf), which the
  # chart renders as N8N_WEBHOOK_URL on main, worker, and webhook-processor
  # pods (templates/_env.tpl). Also backs the legacy WEBHOOK_URL env var the
  # module still sends directly (local.n8n_legacy_webhook_url_env below) for
  # images that may predate n8n 2.30.0, so the two never drift apart.
  effective_webhook_url = coalesce(var.n8n_webhook_url, "https://${local.n8n_fqdn}")

  # Public editor/OAuth base URL: always the canonical n8n_fqdn host, never
  # the webhook host above, even when n8n_webhook_url splits webhooks to a
  # different host. Passed to the chart as editor.url (n8n.tf), which the
  # chart renders as N8N_EDITOR_BASE_URL on main, worker, and webhook-processor
  # pods (templates/_env.tpl).
  n8n_editor_url = "https://${local.n8n_fqdn}"

  # Google Cloud partner consumption tracking (goog-partner-solution). Empty
  # map when unset so every consumer (local.gcp_labels in network.tf, node VM
  # resource_labels, n8n podLabels, PD CSI disk labels) merges it unconditionally.
  google_partner_attribution_labels = var.google_partner_attribution_label == "" ? {} : {
    "goog-partner-solution" = var.google_partner_attribution_label
  }

  # The chart's podLabels value (helm_release.n8n in n8n.tf), kept here so a
  # plan-time test can assert it: helm_release.values is unknown under mocks.
  n8n_pod_labels_values = length(local.google_partner_attribution_labels) == 0 ? {} : {
    podLabels = local.google_partner_attribution_labels
  }

  # (GCP labels live in local.gcp_labels, network.tf.)

  # ── n8n_extra_env collision guard ──────────────────────────────────────────
  # The chart (2.0+) delivers environment variables as flat per-component maps
  # (env.shared/env.worker/etc, decisions/0012-env-as-per-component-maps.md in
  # n8n-io/n8n-hosting), merged with later maps and the caller's own map
  # winning on a repeated name within one merge. var.n8n_extra_env feeds
  # env.shared (n8n.tf), so any name it sets overrides the module's own value
  # for that name within the module's own merge, and the chart independently
  # fails the whole render if a name collides with one the chart itself
  # computes (n8n.validateEnv). These two lists are the reserved surface the
  # escape hatch must not touch: connection, identity, storage, license, and
  # topology vars whose override would silently break or hijack the
  # deployment (names the chart does not already guard against on its own).
  #
  # Exact names: set by the module in env.shared / the n8n secret, plus the
  # chart-rendered identity/topology/storage/license vars not covered by a
  # prefix below. Keep in sync with the env.shared merge in n8n.tf and the
  # chart values the module sets (database/redis/s3/multiMain/license/
  # secretRefs/editor/webhook).
  n8n_managed_env_names = concat([
    # Set by the module in env.shared or the n8n secret.
    "N8N_ENCRYPTION_KEY",
    "N8N_LOG_LEVEL",
    "N8N_LOG_OUTPUT",
    "N8N_ENFORCE_SETTINGS_FILE_PERMISSIONS",
    "N8N_METRICS",
    "N8N_REINSTALL_MISSING_PACKAGES",
    "N8N_COMMUNITY_PACKAGES_PREVENT_LOADING",
    # WEBHOOK_URL is deliberately absent: it is in n8n_deprecated_env_names.
    "N8N_WEBHOOK_URL",
    "N8N_TEMPLATES_ENABLED",
    "N8N_PERSONALIZATION_ENABLED",
    "N8N_OTEL_ENABLED",
    "N8N_OTEL_EXPORTER_OTLP_ENDPOINT",
    "N8N_OTEL_EXPORTER_OTLP_HEADERS",
    "N8N_OTEL_EXPORTER_SERVICE_NAME",
    "N8N_OTEL_TRACES_SAMPLE_RATE",
    "N8N_OTEL_TRACES_INCLUDE_NODE_SPANS",
    "N8N_OTEL_TRACES_INJECT_OUTBOUND",
    "N8N_OTEL_TRACES_PRODUCTION_ONLY",
    "N8N_LOG_STREAMING_MANAGED_BY_ENV",
    "N8N_LOG_STREAMING_DESTINATIONS",
    "N8N_DISABLED_MODULES",
    "N8N_EXTERNAL_SECRETS_UPDATE_INTERVAL",
    "N8N_CUSTOM_EXTENSIONS",
    "N8N_LICENSE_DETACH_FLOATING_ON_SHUTDOWN",
    "N8N_EXECUTION_DATA_STORAGE_MODE",
    "NODE_EXTRA_CA_CERTS",
    # Redis command-channel prefix (task 7.1), synchronized with the chart's
    # redis.prefix (Bull queue keys, set unconditionally as "" or the
    # supplied value in n8n.tf) via var.redis_key_prefix. Emitted only when
    # var.redis_key_prefix is non-null (see the env.shared merge in n8n.tf).
    "N8N_REDIS_KEY_PREFIX",
    # Community registry and security-related runtime controls (task 15),
    # emitted only when their respective input is non-null (see the
    # env.shared merge in n8n.tf).
    "N8N_COMMUNITY_PACKAGES_REGISTRY",
    "N8N_UNVERIFIED_PACKAGES_ENABLED",
    "N8N_COMPRESSION_NODE_MAX_DECOMPRESSED_SIZE_BYTES",
    "N8N_COMPRESSION_NODE_MAX_ZIP_ENTRIES",
    # Rendered by the chart from executions.data (n8n_executions_data_save_*
    # in variables.tf via local.n8n_executions_data). Reserved even though
    # the module already sets a value for each (rather than leaving them
    # unset when at their default), since env.shared would otherwise
    # silently override the caller's chosen save policy.
    "EXECUTIONS_DATA_SAVE_ON_SUCCESS",
    "EXECUTIONS_DATA_SAVE_ON_ERROR",
    "EXECUTIONS_DATA_SAVE_ON_PROGRESS",
    "EXECUTIONS_DATA_SAVE_MANUAL_EXECUTIONS",
    # Chart-rendered from executions.pruning.enabled (n8n_pruning_enabled,
    # n8n.tf), unconditionally, same reasoning as the EXECUTIONS_DATA_SAVE_*
    # names above: a caller duplicate through n8n_extra_env would otherwise
    # reach the chart's own render failure (n8n.validateEnv) at apply time
    # instead of this plan-time guard.
    "EXECUTIONS_DATA_PRUNE",
    # Chart-rendered from redis.worker.timeout (values.yaml), gated only on
    # queueMode.enabled (always set here) with no per-setting guard, unlike
    # the three lockDuration/lockRenewTime/stalledInterval names covered by
    # the QUEUE_ prefix below: this key always renders, so an env.shared
    # duplicate would fail the chart's own render (n8n.validateEnv) rather
    # than silently override it. n8n_graceful_shutdown_timeout is the
    # supported way to change this value.
    "N8N_GRACEFUL_SHUTDOWN_TIMEOUT",
    # Rendered by the chart from module values (identity, topology, storage,
    # license, editor/webhook URLs). DB_*, QUEUE_*, N8N_RUNNERS_*,
    # N8N_EXTERNAL_STORAGE_S3_*, N8N_MULTI_MAIN_*, and AWS_* are covered by
    # n8n_managed_env_prefixes. N8N_HOST/N8N_PORT/N8N_PROTOCOL are not
    # reserved here: chart 2.0 no longer reads N8N_HOST/N8N_PROTOCOL at all
    # (n8n builds its public URLs from editor.url/webhook.url instead, both
    # always set by this module), and N8N_PORT is covered by the N8N_PORT
    # entry below.
    "EXECUTIONS_MODE",
    "OFFLOAD_MANUAL_EXECUTIONS_TO_WORKERS",
    "N8N_DEFAULT_BINARY_DATA_MODE",
    "N8N_LICENSE_ACTIVATION_KEY",
    # Always chart-rendered from service.port (templates/_env.tpl), on every
    # n8n process including workers (chart 2.0, n8n-hosting#250).
    "N8N_PORT",
    # Always chart-rendered from editor.url (n8n.tf always sets it); see
    # n8n_editor_url above.
    "N8N_EDITOR_BASE_URL",
    "N8N_DISABLE_PRODUCTION_MAIN_PROCESS",
    "N8N_NATIVE_PYTHON_RUNNER",
    # Set by the module in env.shared (n8n.tf, all pods) once
    # n8n_worker_pools is non-empty; N8N_WORKER_POOL_NAME is stamped by the
    # chart itself per rendered pool container (worker-pools.tf).
    "N8N_WORKER_POOLS_ENABLED",
    "N8N_WORKER_POOL_NAME",
    "TZ",
    ],
    # N8N_LICENSE_CERT is reserved only while n8n_license_cert_secret_ref is
    # set, because only then does the module render it (local.n8n_license_cert_env).
    # Before that input existed, n8n_extra_env, n8n_worker_extra_env, and pool
    # extra_env accepted N8N_LICENSE_CERT. Reserving it unconditionally would
    # reject that existing usage at plan time on upgrade, for a collision that
    # cannot occur when the input is null. Same approach as terraform-aws-n8n.
    local.n8n_license_uses_cert ? ["N8N_LICENSE_CERT"] : [],
    # N8N_CONCURRENCY_PRODUCTION_LIMIT is reserved ONLY while
    # n8n_execution_concurrency_limit is not -1 or n8n_worker_concurrency is
    # set, the same conditional pattern as N8N_LICENSE_CERT above. With
    # neither, the module emits nothing in env.worker (n8n.tf) and the name
    # is free for a caller to use directly. With the limit set, the module's
    # own env.worker merge places N8N_CONCURRENCY_PRODUCTION_LIMIT after
    # n8n_worker_extra_env_map, so a caller entry of the same name would be
    # silently shadowed on workers (and, through n8n_extra_env's env.shared,
    # still shadowed there by the chart's per-component merge) rather than
    # reaching the chart failure n8n.validateEnv would otherwise raise on a
    # literal duplicate. With n8n_worker_concurrency set, a caller entry would
    # put the variable next to queueMode.workerConcurrency, which chart 2.0
    # rejects at render (terraform-aws-n8n#206).
    var.n8n_execution_concurrency_limit != -1 || var.n8n_worker_concurrency != null ? ["N8N_CONCURRENCY_PRODUCTION_LIMIT"] : [],
    # CREDENTIALS_OVERWRITE_DATA/CREDENTIALS_OVERWRITE_DATA_FILE are reserved
    # only while n8n_credentials_overwrite_secret_ref is set (the module then
    # renders CREDENTIALS_OVERWRITE_DATA_FILE in env.shared,
    # local.n8n_credentials_overwrite_env below), the same conditional
    # pattern as N8N_LICENSE_CERT/N8N_CONCURRENCY_PRODUCTION_LIMIT above.
    # Previously reserved only against n8n_extra_env, via a dedicated
    # validation on n8n_credentials_overwrite_secret_ref itself
    # (variables.tf); that left n8n_worker_extra_env and a worker pool's
    # extra_env free to set CREDENTIALS_OVERWRITE_DATA_FILE in env.worker,
    # which the chart loads after env.shared and so silently overrides the
    # module's own value on every worker pod. Reserving it here instead
    # covers all three env passthroughs with one list, matching the
    # N8N_LICENSE_CERT precedent.
    local.n8n_credentials_overwrite_enabled ? ["CREDENTIALS_OVERWRITE_DATA", "CREDENTIALS_OVERWRITE_DATA_FILE"] : [],
  )

  # Env vars n8n has deprecated and logs a warning for on every start. The
  # module does not set these on a current image (WEBHOOK_URL has one
  # exception, noted below), and the n8n_extra_env/n8n_worker_extra_env/pool
  # extra_env inputs reject them so a caller cannot bring the warning back
  # either.
  n8n_deprecated_env_names = [
    # Ignored from n8n 2.0, the oldest release this module supports. Charts
    # before 1.14.0 still render it from their own default; the module never
    # sends s3.storage.availableModes.
    "N8N_AVAILABLE_BINARY_DATA_MODES",
    # Superseded by N8N_WEBHOOK_URL in n8n 2.30.0. Still sent when the image
    # is not known to be 2.30.0 or newer
    # (local.n8n_needs_legacy_webhook_url_env), since an older image cannot
    # read the successor.
    "WEBHOOK_URL",
  ]

  # Whole env-var families the module/chart owns, matched by prefix so the guard
  # stays correct when the chart adds new members. This intentionally fails
  # closed: it also blocks DB_*/QUEUE_* *tuning* vars the module does not set
  # today (e.g. DB_LOGGING_ENABLED). If a caller has a genuine need for one, add
  # an exact-match carve-out rather than narrowing the prefix.
  n8n_managed_env_prefixes = [
    "DB_",
    "QUEUE_",
    "N8N_RUNNERS_",
    "N8N_EXTERNAL_STORAGE_S3_",
    "N8N_MULTI_MAIN_",
    "AWS_",
  ]

  # External Secrets (D7): the master switch maps to n8n's comma-separated
  # N8N_DISABLED_MODULES module-disable list. Only one module is disabled
  # today, but the list shape keeps this extensible without reshaping the env
  # var wiring in n8n.tf.
  n8n_disabled_modules = join(",", compact([
    var.n8n_external_secrets_enabled ? "" : "external-secrets",
  ]))

  # ── n8n Kubernetes ServiceAccount ownership ────────────────────────────────
  # The chart creating its own ServiceAccount is the arrangement we want, with
  # one exception: n8n_image_pull_secrets. Chart 1.x rendered imagePullSecrets
  # nowhere, so the module attaches the secrets to a ServiceAccount it owns
  # (serviceAccount.create = false with an externally managed name). Chart 2.0
  # renders a top-level imagePullSecrets value natively (n8n-hosting#180), but
  # the module deliberately keeps this takeover: switching an existing
  # deployment to the chart's own account changes the pods' Kubernetes
  # ServiceAccount and so their Workload Identity principal. Terraform deletes
  # the old account and replaces the binding before Helm replaces the pods,
  # and a live upgrade test measured up to about 3 minutes 43 seconds in which
  # running pods got no Google credentials from the metadata server. Same
  # design as terraform-aws-n8n, which also keeps its takeover on chart 2.0.
  #
  # The module-managed account uses a different name than the chart's default
  # (var.n8n_kube_svc_account) so enabling n8n_image_pull_secrets on an
  # already-applied stack does not collide with the account Helm still owns;
  # the Workload Identity binding (workload_identity.tf) targets whichever name
  # is effective.
  n8n_manages_service_account = length(var.n8n_image_pull_secrets) > 0
  n8n_service_account_name    = local.n8n_manages_service_account ? "${var.n8n_kube_svc_account}-pull" : var.n8n_kube_svc_account
}

# ── Ownership-neutral effective coordinates ──────────────────────────────────
# n8n wiring, controller wiring, and outputs consume these locals instead of
# branching on ownership themselves, so every downstream file speaks one
# ownership-neutral contract regardless of whether a layer is module-managed
# or customer-managed. Resource-level `count` gating for each layer lands in
# its own task section (network.tf / gke.tf / memorystore.tf / gcs.tf); until
# then the "managed" branch below still points at the unconditional resource,
# and the "existing" branch is exercised only through its variable contract.

locals {
  # Network and Private Service Access. Shared VPC: the existing network can
  # live in a different host project than project_id.
  effective_network_project_id = coalesce(var.existing_network_project_id, var.project_id)

  effective_network_self_link = var.create_network ? google_compute_network.n8n[0].self_link : "projects/${local.effective_network_project_id}/global/networks/${var.existing_network_name}"
  effective_network_id        = var.create_network ? google_compute_network.n8n[0].id : local.effective_network_self_link

  effective_subnetwork_self_link = var.create_network ? google_compute_subnetwork.n8n[0].self_link : "projects/${local.effective_network_project_id}/regions/${var.gcp_region}/subnetworks/${var.existing_subnetwork_name}"

  effective_pods_range_name     = var.create_network ? "${local.name_prefix}-pods" : var.existing_pods_range_name
  effective_services_range_name = var.create_network ? "${local.name_prefix}-services" : var.existing_services_range_name

  # GKE cluster. The existing-cluster branch reads data.google_container_cluster.existing
  # (gke.tf), whose lifecycle postconditions enforce the observable
  # VPC-native/Workload Identity prerequisites before these locals resolve.
  effective_gke_cluster_name           = var.create_gke ? google_container_cluster.n8n[0].name : var.existing_gke_cluster_name
  effective_gke_cluster_endpoint       = var.create_gke ? google_container_cluster.n8n[0].endpoint : data.google_container_cluster.existing[0].endpoint
  effective_gke_cluster_ca_certificate = var.create_gke ? try(google_container_cluster.n8n[0].master_auth[0].cluster_ca_certificate, null) : try(data.google_container_cluster.existing[0].master_auth[0].cluster_ca_certificate, null)
  # existing_gke_workload_identity_pool is only consulted on the
  # existing-cluster branch; a managed cluster always uses this project's own
  # pool, so a stray reference input cannot silently rewrite the Workload
  # Identity binding (checks.tf's gke_references_ignored_when_managed warns
  # about the ignored input).
  effective_gke_workload_identity_pool = var.create_gke ? "${var.project_id}.svc.id.goog" : coalesce(
    var.existing_gke_workload_identity_pool,
    try(data.google_container_cluster.existing[0].workload_identity_config[0].workload_pool, null),
    "${var.project_id}.svc.id.goog"
  )

  # PostgreSQL. The existing-database branch supplies exactly one password
  # source (n8n_database_password_secret_ref.name is null on the direct-value
  # path); manage_db_secret decides whether n8n.tf's kubernetes_secret.n8n_db
  # is created at all, or whether n8n reads the caller's existing Secret
  # directly (D7) -- true for the external path's Secret-reference source and
  # for the module-managed path's opt-in postgres_password_write_only, which
  # requires n8n_database_password_secret_ref instead (the module cannot copy
  # a write-only value into a Secret it manages). effective_postgres_kms_key_id
  # lives in kms.tf next to the key resources it derives from.
  effective_postgres_host = var.create_postgres_instance ? google_sql_database_instance.n8n[0].private_ip_address : var.n8n_database_host

  manage_db_secret = var.create_postgres_instance ? !var.postgres_password_write_only : (var.n8n_database_password_secret_ref == null)

  effective_db_password_secret_name = local.manage_db_secret ? local.k8s_secret_names.db : var.n8n_database_password_secret_ref.name
  effective_db_password_secret_key  = local.manage_db_secret ? "password" : var.n8n_database_password_secret_ref.key

  # ── PostgreSQL TLS server-certificate verification (opt-in) ────────────────
  # db_postgresdb_ssl_reject_unauthorized is validated (variables.tf) to only
  # ever be true when db_postgresdb_ssl_enabled = true and
  # create_postgres_instance = false, so postgres_ssl_ca_active never fires
  # for the module-managed Cloud SQL path.
  #
  # The CA reaches n8n through the chart's own database.ssl.ca value, the same
  # design as terraform-azurerm-n8n and terraform-aws-n8n#178: the chart
  # renders it into its ConfigMap as DB_POSTGRESDB_SSL_CA (PEM content), so a
  # CA change rolls the pods through the chart's checksum/config annotation
  # and a failed upgrade's atomic rollback restores the previous CA. There is
  # no module-managed Kubernetes object to delete before the Helm upgrade.
  #
  # The chart renders DB_POSTGRESDB_SSL_CA only inside `if database.ssl.enabled`,
  # so enabled is true here. rejectUnauthorized = true stops the chart from
  # rendering its own DB_POSTGRESDB_SSL_REJECT_UNAUTHORIZED (it does so only
  # when the value is false), leaving local.n8n_postgres_ssl_env below the
  # sole owner of that name. The chart also renders DB_POSTGRESDB_SSL_ENABLED
  # from its ConfigMap unconditionally whenever database.ssl.enabled is true
  # (n8n-io/n8n-hosting#175, unchanged through chart 2.0's restructuring), so
  # the module omits its own DB_POSTGRESDB_SSL_ENABLED entry in this path,
  # see local.n8n_postgres_ssl_env below.
  #
  # An empty map when inactive, merged into helm_release.n8n's database
  # values (n8n.tf), so a caller who never sets the CA sees no values diff.
  # trimspace keeps whitespace-only edits to the caller's PEM file (e.g. a
  # trailing newline) from rolling the pods.
  postgres_ssl_ca_active = var.db_postgresdb_ssl_reject_unauthorized && var.db_postgresdb_ssl_ca_pem != null

  n8n_database_ssl_values = local.postgres_ssl_ca_active ? {
    ssl = {
      enabled            = true
      rejectUnauthorized = true
      ca                 = trimspace(var.db_postgresdb_ssl_ca_pem)
    }
  } : {}

  # DB_POSTGRESDB_SSL_* env fragment for helm_release.n8n's env.shared
  # (n8n.tf). Kept as a named local so its shape is directly assertable under
  # the mock provider, where helm_release.values is unknown at plan time
  # (AGENTS.md's known mock-provider limitations).
  #
  # Chart 2.0 renders DB_POSTGRESDB_SSL_ENABLED itself, unconditionally,
  # whenever database.ssl.enabled is true (templates/_env.tpl), and fails the
  # render on a second source for the same name (n8n.validateEnv). database.ssl
  # is only ever set to {enabled: true, ...} on the CA path
  # (local.n8n_database_ssl_values above, gated on postgres_ssl_ca_active), so
  # DB_POSTGRESDB_SSL_ENABLED is omitted from this map on that path and the
  # chart is the sole source for it; on every other path (SSL on with no CA,
  # or SSL off) database.ssl.enabled stays at the chart's own default (false)
  # and this module remains the sole source. DB_POSTGRESDB_SSL_REJECT_UNAUTHORIZED
  # never collides: the chart only renders it (as "false") when
  # database.ssl.rejectUnauthorized is false, and the CA path always sets that
  # to true, so the module's own "true" here (tostring(false) renders the same
  # literal "false" the module hardcoded previously, so a caller who never
  # sets db_postgresdb_ssl_reject_unauthorized sees no plan diff) is never a
  # second source for that name either.
  n8n_postgres_ssl_env = merge(
    local.postgres_ssl_ca_active ? {} : {
      DB_POSTGRESDB_SSL_ENABLED = var.db_postgresdb_ssl_enabled ? "true" : "false"
    },
    var.db_postgresdb_ssl_enabled ? {
      DB_POSTGRESDB_SSL_REJECT_UNAUTHORIZED = tostring(var.db_postgresdb_ssl_reject_unauthorized)
    } : {},
  )

  # Namespace: the name is the same whether the module creates it or not.
  effective_namespace = var.n8n_kube_namespace

  # Names of the Kubernetes Secrets the module owns (create_kubernetes_resources
  # = true) or, with create_kubernetes_resources = false, expects the operator
  # to create. One map so the resources, the Helm values, KEDA's
  # TriggerAuthentication and the documentation cannot drift: the values
  # reference these names whether or not a resource exists, so they must not be
  # read from a resource attribute.
  k8s_secret_names = {
    core              = "n8n-enterprise-secrets"
    license           = "n8n-license-secret"
    db                = "n8n-enterprise-db-secret"
    redis             = "n8n-redis-secret"
    redis_auth        = "n8n-redis-auth-secret"
    redis_username    = "n8n-redis-username-secret"
    redis_tls         = "n8n-redis-tls-secret"
    ca_bundle         = "n8n-ca-bundle-secret"
    s3                = "n8n-s3-secret"
    task_runner_token = "n8n-task-runner-token"
  }

  # Core Secret (D7): mirrors the PostgreSQL/Redis password-source pattern.
  # manage_core_secret decides whether n8n.tf's kubernetes_secret.n8n (and the
  # encryption key it wraps) is created at all, or whether n8n reads the
  # caller's existing core Secret directly via secretRefs.existingSecret.
  manage_core_secret         = var.existing_n8n_core_secret_name == null
  effective_core_secret_name = local.manage_core_secret ? local.k8s_secret_names.core : var.existing_n8n_core_secret_name

  # effective_encryption_key: the direct var.n8n_encryption_key when supplied,
  # else the generated random_id (n8n.tf only creates that resource when
  # manage_core_secret is true and no direct key was supplied), else null for
  # an unread external core Secret, and always null with
  # create_kubernetes_resources = false (the operator owns the core Secret and
  # the module generates no key).
  effective_encryption_key = local.manage_core_secret && var.create_kubernetes_resources ? coalesce(var.n8n_encryption_key, try(random_id.n8n_encryption_key[0].hex, null)) : null

  # License (D7 continued): a direct n8n_license_key wraps into a dedicated
  # module-managed Secret (n8n.tf's kubernetes_secret.n8n_license) instead of
  # rendering the literal activation key into Helm values; a caller-supplied
  # n8n_license_key_secret_ref is used as-is and creates no managed Secret.
  # n8n_license_cert_secret_ref (offline activation) creates no managed Secret
  # either, and is rendered through env.shared instead of
  # license.existingSecret, so the effective_license_secret_* locals are null
  # on that path and local.n8n_license_values omits existingSecret entirely
  # (see local.n8n_license_cert_env for the N8N_LICENSE_CERT entry it emits
  # instead). All three sources remain mutually exclusive (variables.tf's
  # validation), so at most one of these branches is ever active. With
  # create_kubernetes_resources = false none may be set (as in
  # terraform-aws-n8n and terraform-azurerm-n8n): the values then name the
  # built-in license Secret, which the operator creates, the same name and key
  # kubernetes_secret.n8n_license uses on the direct-key path.
  manage_license_secret = var.n8n_license_key != null
  n8n_license_uses_cert = var.n8n_license_cert_secret_ref != null
  n8n_license_uses_ref  = var.n8n_license_key_secret_ref != null

  effective_license_secret_name = local.n8n_license_uses_cert ? null : (local.n8n_license_uses_ref ? var.n8n_license_key_secret_ref.name : local.k8s_secret_names.license)
  effective_license_secret_key  = local.n8n_license_uses_cert ? null : (local.n8n_license_uses_ref ? var.n8n_license_key_secret_ref.key : "license-key")

  # The chart's license values (helm_release.n8n, n8n.tf). Kept as a named
  # local so its shape is assertable under the mock provider, where
  # helm_release.values is unknown at plan time. The license is always
  # delivered by Secret reference, never activationKey, so no literal
  # activation key renders into Helm values or pod specs. On the
  # offline-certificate path existingSecret is omitted, the same as
  # terraform-aws-n8n and terraform-azurerm-n8n: the chart then falls back to
  # its own default (empty name) and its license helper emits no
  # N8N_LICENSE_ACTIVATION_KEY. license.enabled stays true on every path,
  # because the chart also gates N8N_MULTI_MAIN_SETUP_ENABLED on
  # license.enabled alone, not on which credential backs it; turning it off
  # would silently break multi-main leader election.
  n8n_license_values = merge(
    {
      enabled       = true
      activationKey = ""
    },
    local.n8n_license_uses_cert ? {} : {
      existingSecret = {
        name = local.effective_license_secret_name
        key  = local.effective_license_secret_key
      }
    },
  )

  # Offline license activation (N8N_LICENSE_CERT): rendered through the
  # shared env.shared map (n8n.tf) rather than the chart's
  # license.existingSecret block. The pinned chart's license helper
  # (n8n.secretEnv) only ever maps license.existingSecret to
  # N8N_LICENSE_ACTIVATION_KEY - it has no cert equivalent - so the
  # certificate Secret is wired in as an env.shared reference entry
  # ({ secretKeyRef = {...} }), the same reference shape the chart itself
  # accepts for a user-supplied env.<component> entry (n8n.isEnvRef,
  # templates/_env.tpl). Empty map (no entry) unless n8n_license_cert_secret_ref
  # is set.
  n8n_license_cert_env = local.n8n_license_uses_cert ? {
    N8N_LICENSE_CERT = {
      secretKeyRef = {
        name = var.n8n_license_cert_secret_ref.name
        key  = var.n8n_license_cert_secret_ref.key
      }
    }
  } : {}

  # Secret-reference alternatives for two env values that usually carry
  # credentials. A literal env.shared value lands in the chart's env
  # ConfigMap (templates/_env.tpl: "Literals go in the ConfigMaps;
  # references go in the explicit env list"), so anyone who can read
  # ConfigMaps in the namespace could read it. A { secretKeyRef = {...} }
  # value stays in the Secret and reaches each container through its
  # explicit env list. Same reference shape as n8n_license_cert_env above.
  # Each is mutually exclusive with its literal input (validated on the
  # _secret_ref variable) and empty while its master switch is off, the same
  # gating the literal gets in n8n.tf. Kept apart from the literal inputs,
  # which are sensitive, so tests can assert these shapes directly, and
  # merged into env.shared on their own because a reference value is an
  # object, not a string.
  n8n_otel_headers_secret_env = var.n8n_otel_exporter_otlp_headers_secret_ref == null ? {} : (
    var.n8n_otel_enabled ? {
      N8N_OTEL_EXPORTER_OTLP_HEADERS = {
        secretKeyRef = {
          name = var.n8n_otel_exporter_otlp_headers_secret_ref.name
          key  = var.n8n_otel_exporter_otlp_headers_secret_ref.key
        }
      }
    } : {}
  )

  n8n_log_streaming_destinations_secret_env = var.n8n_log_streaming_destinations_secret_ref == null ? {} : (
    var.n8n_log_streaming_managed_by_env ? {
      N8N_LOG_STREAMING_DESTINATIONS = {
        secretKeyRef = {
          name = var.n8n_log_streaming_destinations_secret_ref.name
          key  = var.n8n_log_streaming_destinations_secret_ref.key
        }
      }
    } : {}
  )

  # Redis. ACL usernames are meaningful only on the external path; managed
  # Memorystore has no concept of one. manage_redis_secret/
  # effective_redis_password_secret_* mirror PostgreSQL's D7 password-source
  # pattern: managed AUTH wraps the generated auth_string (keda.tf's
  # kubernetes_secret.redis_auth), external Redis accepts a direct value
  # (wrapped in n8n.tf's kubernetes_secret.n8n_redis) or an existing Secret
  # reference used as-is. manage_redis_tls_ca identifies the module-managed
  # Memorystore TLS path whose Google CA must be trusted explicitly by n8n and
  # KEDA. manage_redis_trigger_auth/manage_redis_username_secret decide whether
  # KEDA gets a TriggerAuthentication and username Secret. Any of a password,
  # a username or the managed CA gets the TriggerAuthentication, so KEDA
  # receives every credential n8n uses. With a username and no password
  # (a `nopass` ACL user) KEDA 2.21's go-redis client still sends no AUTH, so
  # the scaler needs Redis to allow unauthenticated queue reads; only a
  # password makes it AUTH as the username. An empty external redis_username
  # counts as unset.
  effective_redis_host        = var.create_redis_instance ? google_redis_instance.n8n[0].host : var.redis_host
  effective_redis_port        = var.create_redis_instance ? google_redis_instance.n8n[0].port : var.redis_port
  effective_redis_tls_enabled = var.create_redis_instance ? var.redis_transit_encryption_enabled : var.redis_tls_enabled
  effective_redis_username    = var.create_redis_instance || var.redis_username == "" ? null : var.redis_username

  manage_redis_secret = !var.create_redis_instance && var.redis_password != null

  effective_redis_password_secret_name = var.create_redis_instance ? (
    var.redis_auth_enabled ? local.k8s_secret_names.redis_auth : null
    ) : (
    var.redis_password_secret_ref != null ? var.redis_password_secret_ref.name : (
      local.manage_redis_secret ? local.k8s_secret_names.redis : null
    )
  )
  effective_redis_password_secret_key = var.create_redis_instance ? (
    var.redis_auth_enabled ? "password" : null
    ) : (
    var.redis_password_secret_ref != null ? var.redis_password_secret_ref.key : (
      local.manage_redis_secret ? "password" : null
    )
  )

  manage_redis_tls_ca          = var.create_redis_instance && var.redis_transit_encryption_enabled
  manage_redis_username_secret = local.effective_redis_username != null
  manage_redis_trigger_auth    = local.effective_redis_password_secret_name != null || local.manage_redis_username_secret || local.manage_redis_tls_ca
  effective_redis_key_prefix   = coalesce(var.redis_key_prefix, "bull")

  # Bull queue key names KEDA (n8n.tf) and the opt-in Redis exporter
  # (observability.tf, section 16) both watch, sharing the same prefix as
  # n8n's own Bull queue and command-channel keys (redis.prefix /
  # N8N_REDIS_KEY_PREFIX below) so all three consumers agree on which lists
  # hold queued and in-flight jobs.
  effective_redis_queue_keys = {
    waiting = "${local.effective_redis_key_prefix}:jobs:wait"
    active  = "${local.effective_redis_key_prefix}:jobs:active"
  }

  # Queue lock/stall tuning and graceful shutdown timeout (redis.worker in
  # the chart): built as one nested map, not four independent top-level
  # merge() calls in n8n.tf, so setting only one of the four values cannot
  # shallow-merge over and discard the chart's own defaults for the others
  # (each key is present in this map only when its corresponding variable is
  # non-null; Helm still supplies its own default for any key absent here).
  n8n_queue_worker_chart_overrides = merge(
    var.n8n_queue_worker_lock_duration != null ? { lockDuration = var.n8n_queue_worker_lock_duration } : {},
    var.n8n_queue_worker_lock_renew_time != null ? { lockRenewTime = var.n8n_queue_worker_lock_renew_time } : {},
    var.n8n_queue_worker_stalled_interval != null ? { stalledInterval = var.n8n_queue_worker_stalled_interval } : {},
    var.n8n_graceful_shutdown_timeout != null ? { timeout = var.n8n_graceful_shutdown_timeout } : {},
  )

  # The chart's values.yaml default for redis.worker.timeout, in seconds, as of
  # the pinned n8n_chart_version (2.0.0). Used only by
  # check.graceful_shutdown_fits_grace_period (checks.tf) for callers who leave
  # n8n_graceful_shutdown_timeout null. tests/scripts/check-n8n-chart.sh reads
  # this line and fails if the rendered chart default differs, so a chart bump
  # that moves the default fails there until this value is updated.
  n8n_chart_default_graceful_shutdown_timeout = 30

  # True only when that default is known to be what the pods run: the input is
  # unset and the chart comes from the upstream repository. A custom
  # n8n_chart_repository may carry a different default, so the check stays
  # quiet there rather than warn on a number it cannot verify. Deliberately not
  # gated on n8n_chart_version: every published upstream chart, 1.0.0 through
  # 2.0.0 (n8n-io/n8n-hosting#250) including 1.11.0-preview.workerpools.1,
  # defaults redis.worker.timeout to 30 and renders it unconditionally
  # (verified by pulling each tag), so an exact-version gate would only
  # silence a correct warning on older pins. A future chart that moves the
  # default fails check-n8n-chart.sh once the module's pin reaches it;
  # matches terraform-aws-n8n#148.
  n8n_graceful_shutdown_default_applies = (
    var.n8n_graceful_shutdown_timeout == null &&
    var.n8n_chart_repository == "oci://ghcr.io/n8n-io/n8n-helm-chart"
  )

  # GCS bucket. HMAC identity/key ownership (gcs.tf) is independent of bucket
  # ownership and already exposes its own locals (hmac_sa_email, etc.).
  # effective_gcs_kms_key_id lives in kms.tf next to the key resources it
  # derives from.
  effective_gcs_bucket_name = var.create_gcs_bucket ? google_storage_bucket.n8n[0].name : var.existing_gcs_bucket_name

  # Stable service and route contract exposed for customer-managed ingress.
  # These are the n8n Helm chart's fixed service names/port for the release
  # name "n8n" (see helm_release.n8n in n8n.tf).
  effective_main_service_name    = "n8n-main"
  effective_webhook_service_name = "n8n-webhook-processor"
  effective_service_port         = 5678
  effective_main_route_prefixes  = ["/"]

  # Paths that must reach the webhook processors rather than the mains: the
  # five endpoint families n8n disables on the main pods when production
  # webhooks are off (packages/cli/src/abstract-server.ts, the
  # `if (this.webhooksEnabled)` block), plus two fixed callback paths.
  #
  # The Slack and Telegram human-in-the-loop callbacks are NOT sub-paths of
  # /webhook-waiting. The same block registers them by appending a suffix to
  # the endpoint name with no slash (-slack and -telegram,
  # packages/core/src/utils/hitl-callback-reference.ts), from n8n 2.32.0,
  # giving /webhook-waiting-slack and /webhook-waiting-telegram. A Prefix
  # rule for /webhook-waiting matches whole path elements only under GKE's
  # Ingress controller, so each callback needs its own entry or it falls
  # through to the catch-all and n8n-main answers 404 (terraform-aws-n8n#211).
  #
  # So this list is not only the five prefix families: n8n also registers
  # fixed-path routes in that block. When bumping the n8n chart or image,
  # re-read the whole block for new routes rather than assuming the five
  # families cover them. Nothing automated compares this list to n8n.
  #
  # Append new entries at the end. The list is exposed as the
  # n8n_webhook_route_prefixes output, so reordering it moves entries a
  # caller may read by position. Order does not affect routing: no entry
  # matches a path another entry matches, and the "/" catch-all is declared
  # after this list in n8n.tf.
  effective_webhook_route_prefixes = [
    "/webhook",
    "/webhook-waiting",
    "/form",
    "/form-waiting",
    "/mcp",
    "/webhook-waiting-slack",
    "/webhook-waiting-telegram",
  ]

  # Additional ingress hosts: canonical hostname first, then every configured
  # n8n_additional_domains entry, normalized to lowercase (the variable's own
  # validation already rejects duplicates and a repeat of n8n_fqdn
  # case-insensitively). n8n_fqdn itself is passed through unchanged,
  # matching every other consumer of local.n8n_fqdn. Consumed by the managed
  # Ingress rules/TLS, Cloud DNS records, ManagedCertificate domains, and
  # self-signed cert SANs (n8n.tf/dns.tf/crds.tf), and exposed unconditionally
  # via the n8n_ingress_hosts output so a customer-managed ingress can route
  # the same effective list.
  n8n_effective_additional_domains = [for d in var.n8n_additional_domains : lower(d)]
  n8n_effective_ingress_hosts      = concat([local.n8n_fqdn], local.n8n_effective_additional_domains)
}

# ── n8n Helm chart value fragments ───────────────────────────────────────────
# Input-derived fragments of helm_release.n8n's values (n8n.tf), factored out
# so this change's chart-rendering script (tests/scripts/check-n8n-chart.sh)
# and later sections (topology-aware main behavior, execution-save controls)
# consume the exact same computed values the release does, rather than a
# second copy of the same formula. Keep this to fragments this change actually
# touches; do not pre-extract chart values unrelated to this change's scope.

locals {
  # Fixed replica counts fall back to n8n_*_fixed_replicas when the caller owns
  # that pod's scaling (n8n_main_hpa_enabled / n8n_webhook_hpa_enabled /
  # n8n_worker_keda_enabled = false); otherwise they seed the initial replica
  # count at the scaler's own minimum, which the HPA/KEDA ScaledObject
  # immediately takes over (D9). n8n_effective_main_replica_count also drives
  # single-main/multi-main topology selection below.
  n8n_effective_main_replica_count    = var.n8n_main_hpa_enabled ? var.n8n_main_hpa_min_replicas : var.n8n_main_fixed_replicas
  n8n_effective_worker_replica_count  = var.n8n_worker_keda_enabled ? var.n8n_worker_keda_min_replicas : var.n8n_worker_fixed_replicas
  n8n_effective_webhook_replica_count = var.n8n_webhook_hpa_enabled ? var.n8n_webhook_hpa_min_replicas : var.n8n_webhook_fixed_replicas

  # ── Single-main / multi-main topology (main-topology capability) ──────────
  # This count-based flag owns rollout and scaling safeguards, not the
  # election override. Staging election at one replica must retain both.
  n8n_single_main = local.n8n_effective_main_replica_count == 1

  # Enable election before increasing replicas in a separate apply. Null
  # preserves the existing count-derived default. False above one is rejected
  # by the input validation; never scale an election-disabled old revision.
  n8n_main_leader_election_enabled = var.n8n_main_leader_election_enabled == null ? !local.n8n_single_main : var.n8n_main_leader_election_enabled

  # Chart requires >=2 replicas for multiMain.enabled (n8n.validate). Stage
  # runtime election through the module-owned environment instead, retaining
  # the chart's one-replica layout and validation. env.shared reaches all
  # n8n roles (main, worker, webhook processor), so staging also rolls
  # workers and webhook processors. Chart 2.0 renders N8N_MULTI_MAIN_SETUP_ENABLED
  # itself only while multiMain.enabled is true (templates/_env.tpl), which
  # the module never sets while single-main, so this never collides with the
  # chart's own value for the name.
  n8n_main_election_staging_env = local.n8n_single_main && local.n8n_main_leader_election_enabled ? {
    N8N_MULTI_MAIN_SETUP_ENABLED = "true"
  } : {}

  # A module-owned main HPA never scales a single-main deployment past its
  # licensed ceiling of one main: single-main clamps the effective maximum to
  # one regardless of the configured n8n_main_hpa_max_replicas, so raising
  # that bound later (without changing the minimum) cannot silently grow past
  # one main pod. capacity.tf's estimate consumes this same effective ceiling.
  n8n_effective_main_hpa_max_replicas = local.n8n_single_main ? 1 : var.n8n_main_hpa_max_replicas

  # At a fixed count of one, Recreate stops the old main before starting its
  # replacement, including when staging election. It does not order a replica
  # increase against a template change; conversion needs separate applies.
  # {} (the chart's own default) leaves multi-main's existing rollout
  # behavior untouched; this does not change worker or webhook strategy.
  n8n_main_strategy = local.n8n_single_main ? { type = "Recreate" } : {}

  # Execution-save policy: the single place both the Helm release
  # (helm_release.n8n.values.executions.data in n8n.tf) and the
  # chart-rendering script read the effective policy from.
  n8n_executions_data = {
    saveOnError          = var.n8n_executions_data_save_on_error
    saveOnSuccess        = var.n8n_executions_data_save_on_success
    saveOnProgress       = var.n8n_executions_data_save_on_progress
    saveManualExecutions = var.n8n_executions_data_save_manual_executions
  }

  # ── Chart-version and image-version gates ──────────────────────────────────
  # Major and minor of n8n_chart_version. Its validation guarantees both are
  # numeric; split("+") drops build metadata as in capacity.tf. A prerelease
  # counts as its own major.minor ("1.14.0-rc.1" reads as 1.14).
  n8n_chart_version_parts = split(".", split("+", var.n8n_chart_version)[0])

  # Whether the running n8n may predate N8N_WEBHOOK_URL (added in 2.30.0) and
  # so still needs the legacy WEBHOOK_URL. Below 2.30.0, n8n builds webhook
  # URLs from WEBHOOK_URL or else from N8N_PROTOCOL://N8N_HOST:N8N_PORT, which
  # here is http://<n8n_fqdn>:5678/. Leaving WEBHOOK_URL out of an old image
  # breaks webhook URLs silently, while sending it to a current one only costs
  # a deprecation warning. So the module drops it only when the tags prove
  # the image is current, and sends it whenever they cannot.
  #
  # The version, when one can be read:
  #   - n8n_image_tag starts with a full MAJOR.MINOR.PATCH version ("2.27.4",
  #     "2.27.4-mypackages"): that version decides.
  #   - Otherwise, for a custom image (n8n_image_repository set) with a
  #     non-null tag and task runners enabled, n8n_task_runner_image_tag,
  #     since that is where callers put the underlying n8n version. It is
  #     never read for a null n8n_image_tag (it only tags the sidecar), nor
  #     with task runners disabled, where the input is documented as ignored.
  #
  # With no readable version, the image counts as current only when
  # n8n_image_tag is null on the default chart repository at chart 1.12.0 or
  # newer, whose appVersion is a concrete 2.39.6 or newer. A floating tag
  # proves nothing: the chart pulls with IfNotPresent, so `stable`, `latest`,
  # or the `stable` default of charts 1.4.0 to 1.11.x can run an older image
  # a node cached earlier. A custom n8n_chart_repository's appVersion cannot
  # be verified. An n8n_image_repository override with a null tag still
  # counts as current: the chart tags it with the same concrete appVersion.
  # Matches terraform-aws-n8n#160, except that a numeric patch is required
  # here: a custom tag such as "2.30.mypackages" carries no full version and
  # must not count as proof of 2.30.0.
  n8n_version_regex = "^v?([0-9]+)\\.([0-9]+)\\.[0-9]+"
  n8n_image_version_core = var.n8n_image_tag == null ? null : try(
    regex(local.n8n_version_regex, var.n8n_image_tag),
    var.n8n_image_repository != null && var.n8n_task_runners_enabled && var.n8n_task_runner_image_tag != null
    ? try(regex(local.n8n_version_regex, var.n8n_task_runner_image_tag), null)
    : null
  )
  n8n_image_known_current = (
    var.n8n_image_tag == null &&
    var.n8n_chart_repository == "oci://ghcr.io/n8n-io/n8n-helm-chart" && (
      tonumber(local.n8n_chart_version_parts[0]) > 1 || (
        tonumber(local.n8n_chart_version_parts[0]) == 1 &&
        tonumber(local.n8n_chart_version_parts[1]) >= 12
      )
    )
  )
  n8n_needs_legacy_webhook_url_env = local.n8n_image_version_core != null ? (
    tonumber(local.n8n_image_version_core[0]) < 2 ? true : (
      tonumber(local.n8n_image_version_core[0]) == 2 && tonumber(local.n8n_image_version_core[1]) < 30
    )
  ) : !local.n8n_image_known_current

  # The legacy WEBHOOK_URL fallback the module sends directly in env.shared
  # (n8n.tf) for images that may predate n8n 2.30.0. N8N_WEBHOOK_URL itself is
  # no longer set here: chart 2.0 renders it from webhook.url
  # (local.effective_webhook_url, set as a top-level chart value in n8n.tf),
  # and a duplicate in env.shared would fail the chart's render
  # (n8n.validateEnv). Kept as a named local (renamed from
  # n8n_webhook_url_env) so tests can assert the fragment the module still
  # owns directly; the release's values are unknown at plan under mocks (see
  # AGENTS.md).
  n8n_legacy_webhook_url_env = local.n8n_needs_legacy_webhook_url_env ? {
    WEBHOOK_URL = local.effective_webhook_url
  } : {}

  # var.n8n_extra_env / var.n8n_worker_extra_env as the flat maps chart 2.0's
  # env.shared / env.worker expect (n8n.tf), converted from the module's
  # stable list(object({name,value})) input shape. merge() of a list of
  # single-key maps, not a `for ... : k => v` map comprehension: the latter
  # errors on a duplicate key unless grouped with `...`, but both variables'
  # own validations already reject duplicate names outright, so last-wins via
  # merge() is purely defensive here and never actually resolves a conflict
  # the variable would have let through un-flagged. Named locals so tests can
  # assert the converted shape under the mock provider (AGENTS.md).
  n8n_extra_env_map        = merge([for e in var.n8n_extra_env : { (e.name) = e.value }]...)
  n8n_worker_extra_env_map = merge([for e in var.n8n_worker_extra_env : { (e.name) = e.value }]...)

  # ── Caller-managed volumes (task 10) ───────────────────────────────────────
  # Transforms var.n8n_extra_volumes/n8n_extra_volume_mounts into the chart's
  # raw Kubernetes extraVolumes/extraVolumeMounts shape (toYaml-passthrough,
  # see templates/deployment-*.yaml), converting each octal default_mode
  # string (e.g. "0440") to the decimal representation Kubernetes' defaultMode
  # field expects (288). n8n.tf concats these after the module's own Redis CA
  # volume/mount so caller mounts coexist with it rather than replacing it.
  n8n_caller_extra_volumes = [
    for v in var.n8n_extra_volumes : merge(
      { name = v.name },
      v.config_map != null ? {
        configMap = merge(
          { name = v.config_map.name },
          v.config_map.items != null ? {
            items = [for i in v.config_map.items : { key = i.key, path = i.path }]
          } : {},
          v.config_map.default_mode != null ? { defaultMode = parseint(v.config_map.default_mode, 8) } : {},
        )
      } : {},
      v.secret != null ? {
        secret = merge(
          { secretName = v.secret.name },
          v.secret.items != null ? {
            items = [for i in v.secret.items : { key = i.key, path = i.path }]
          } : {},
          v.secret.default_mode != null ? { defaultMode = parseint(v.secret.default_mode, 8) } : {},
        )
      } : {},
      v.persistent_volume_claim != null ? {
        persistentVolumeClaim = { claimName = v.persistent_volume_claim.claim_name }
      } : {},
    )
  ]

  n8n_caller_extra_volume_mounts = [
    for m in var.n8n_extra_volume_mounts : merge(
      { name = m.name, mountPath = m.mount_path, readOnly = m.read_only },
      m.sub_path != null ? { subPath = m.sub_path } : {},
    )
  ]

  # ── Credential-overwrite Secret reference (task 11) ────────────────────────
  # Mirrors the managed Redis CA volume's shape: a single-key Secret volume,
  # mounted read-only as one file, added to helm_release.n8n's
  # extraVolumes/extraVolumeMounts (n8n.tf) ahead of any caller-declared
  # n8n_extra_volumes/n8n_extra_volume_mounts. The module never reads
  # var.n8n_credentials_overwrite_secret_ref's Secret value, only its
  # name/key reference.
  n8n_credentials_overwrite_enabled = var.n8n_credentials_overwrite_secret_ref != null

  n8n_credentials_overwrite_volume = local.n8n_credentials_overwrite_enabled ? {
    name = "credentials-overwrite"
    secret = {
      secretName = var.n8n_credentials_overwrite_secret_ref.name
      items = [{
        key  = var.n8n_credentials_overwrite_secret_ref.key
        path = "overwrites.json"
      }]
    }
  } : null

  n8n_credentials_overwrite_mount = local.n8n_credentials_overwrite_enabled ? {
    name      = "credentials-overwrite"
    mountPath = "/etc/n8n/credentials-overwrite/overwrites.json"
    subPath   = "overwrites.json"
    readOnly  = true
  } : null

  n8n_credentials_overwrite_env = local.n8n_credentials_overwrite_enabled ? {
    CREDENTIALS_OVERWRITE_DATA_FILE = local.n8n_credentials_overwrite_mount.mountPath
  } : {}

  # ── Extra CA bundle (n8n_extra_ca_pem) ────────────────────────────────────
  # Node reads one NODE_EXTRA_CA_CERTS file, so the managed Memorystore CA (when
  # present) and the caller's PEM are concatenated into one module-managed
  # Secret. Both are public certificates. Mounted like the Redis CA: a single
  # key, read-only, on every n8n role.
  n8n_extra_ca_enabled = var.n8n_extra_ca_pem != null

  n8n_ca_bundle_pem = local.n8n_extra_ca_enabled ? join("\n", compact([
    local.manage_redis_tls_ca ? trimspace(google_redis_instance.n8n[0].server_ca_certs[0].cert) : "",
    trimspace(var.n8n_extra_ca_pem),
  ])) : null

  # Hash of the whole bundle (Redis CA + caller PEM), so a Memorystore CA
  # rotation also rolls the pods.
  n8n_ca_bundle_checksum = local.n8n_extra_ca_enabled ? sha256(local.n8n_ca_bundle_pem) : null

  n8n_ca_bundle_volume = local.n8n_extra_ca_enabled ? {
    name = "ca-bundle"
    secret = {
      secretName = local.k8s_secret_names.ca_bundle
      items = [{
        key  = "ca.crt"
        path = "ca.crt"
      }]
    }
  } : null

  n8n_ca_bundle_mount = local.n8n_extra_ca_enabled ? {
    name      = "ca-bundle"
    mountPath = "/etc/n8n-certs/ca-bundle.crt"
    subPath   = "ca.crt"
    readOnly  = true
  } : null

  # The env.shared entries for NODE_EXTRA_CA_CERTS and N8N_PROXY_HOPS, kept
  # here so tests can assert them: helm_release.n8n's values are unknown at
  # plan time under the mock provider (see AGENTS.md). Node reads one
  # NODE_EXTRA_CA_CERTS file, so at most one entry: the merged bundle when
  # n8n_extra_ca_pem is set (it already holds the Redis CA), else the
  # Memorystore CA alone.
  n8n_node_extra_ca_certs_env = local.n8n_extra_ca_enabled ? {
    NODE_EXTRA_CA_CERTS = "/etc/n8n-certs/ca-bundle.crt"
    } : local.manage_redis_tls_ca ? {
    NODE_EXTRA_CA_CERTS = "/etc/n8n-certs/redis-ca.crt"
  } : {}

  n8n_proxy_hops_env = var.n8n_proxy_hops != null ? {
    N8N_PROXY_HOPS = tostring(var.n8n_proxy_hops)
  } : {}

  # ── Pod DNS (task 13) ─────────────────────────────────────────
  # var.n8n_dns_config with unset keys removed.
  #
  # Necessary because the variable's optional() attributes materialize as null
  # rather than being absent, and the chart renders dnsConfig with a bare
  # `{{- toYaml . }}`. Passing the variable through directly would emit
  # `nameservers: null` / `searches: null` into the pod spec, which the API
  # server rejects (it expects a list, not null) with an error that names the
  # pod rather than the Helm value, so it is slow to trace back to here.
  #
  # `options` is rebuilt element-by-element for the same reason: an option with
  # no value is legal DNS (`options edns0` carries no value) and must render as
  # `{name: edns0}`, not `{name: edns0, value: null}`.
  n8n_dns_config_options = var.n8n_dns_config == null ? [] : [
    for o in coalesce(var.n8n_dns_config.options, []) :
    o.value == null ? { name = o.name } : { name = o.name, value = o.value }
  ]

  n8n_dns_config_stripped = var.n8n_dns_config == null ? {} : {
    for k, v in {
      nameservers = var.n8n_dns_config.nameservers
      searches    = var.n8n_dns_config.searches
      options     = length(local.n8n_dns_config_options) == 0 ? null : local.n8n_dns_config_options
    } : k => v if v != null
  }

  # Collapsed to null when nothing survives the stripping, so a caller passing
  # `n8n_dns_config = {}` (or all-null attributes) omits the dnsConfig key from
  # the Helm values entirely rather than rendering `dnsConfig: {}`, keeping the
  # variable's "null omits the block entirely" promise true for every
  # equivalent-to-unset shape.
  n8n_dns_config = length(local.n8n_dns_config_stripped) == 0 ? null : local.n8n_dns_config_stripped
}

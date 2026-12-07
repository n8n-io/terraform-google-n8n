# Renders the module's Helm values, across the inputs that change their shape,
# against the pinned chart.
#
# helm_release.values is unknown under plan mocks because the values map reads
# a few attributes only Google Cloud knows (the Cloud SQL private IP and the
# Memorystore host/port/auth_string). This file pins those with
# override_resource (override_during = plan), which makes helm_release.n8n's
# planned `values` known. tests/scripts/check-helm-render.sh runs it with
# `terraform test -verbose -json`, lifts each run's planned values out of the
# plan, and feeds them to `helm template` against the chart version the
# release names. The runs assert nothing themselves; a plain `terraform test`
# only checks that each one plans.
#
# One run per group of inputs that adds, removes or reshapes keys in
# helm_release.n8n's values (n8n.tf). Inputs that only change a scalar (sizes,
# timeouts, replica counts) are not worth a run: the chart's schema checks
# types, and the defaults already render those keys. When you add a branch to
# the values map, add its inputs to the run whose theme fits, or a new run.
#
# Chart 2.0's values schema is strict (additionalProperties: false), so a
# misspelt, retired or misplaced key anywhere in these runs fails the render,
# and so would the apply.
#
# Worker pools (n8n_worker_pools) are deliberately not a run here: the only
# chart build that renders queueMode.workerGroups
# (examples/worker-pools/terraform.tfvars.example's
# 1.11.0-preview.workerpools.1) predates chart 2.0's env-map schema entirely,
# a separate, already-tracked gap (see docs/upgrading-n8n.md's "Out of scope"
# note); rendering it here would just prove an unrelated, older chart's shape,
# not this module's chart-2.0 values.

mock_provider "google" {
  mock_data "google_container_cluster" {
    defaults = {
      endpoint        = "10.0.0.2"
      networking_mode = "VPC_NATIVE"
      master_auth = [{
        client_certificate        = ""
        client_certificate_config = []
        client_key                = ""
        cluster_ca_certificate    = "ZmFrZS1jYQ=="
      }]
      workload_identity_config = [{ workload_pool = "test-project.svc.id.goog" }]
    }
  }

  # The two endpoints the values map reads, and the Workload Identity
  # service account's email (serviceAccount.annotations), and the GCS HMAC
  # access ID (s3.auth.accessKeyId, a literal, unlike the HMAC secret which
  # reaches the chart only through a Kubernetes Secret reference). Without
  # these, values stays unknown at plan and there is nothing to render.
  override_resource {
    target          = google_sql_database_instance.n8n
    override_during = plan
    values          = { private_ip_address = "10.1.2.3" }
  }

  override_resource {
    target          = google_storage_hmac_key.n8n
    override_during = plan
    values          = { access_id = "GOOG1EZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZ" }
  }

  override_resource {
    target          = google_service_account.n8n
    override_during = plan
    values = {
      email = "n8n-test@test-project.iam.gserviceaccount.com"
      name  = "projects/test-project/serviceAccounts/n8n-test@test-project.iam.gserviceaccount.com"
      id    = "projects/test-project/serviceAccounts/n8n-test@test-project.iam.gserviceaccount.com"
    }
  }

  override_resource {
    target          = google_redis_instance.n8n
    override_during = plan
    values = {
      host            = "10.1.2.4"
      port            = 6379
      auth_string     = "not-a-real-redis-auth-token-0123456789"
      server_ca_certs = [{ cert = "-----BEGIN CERTIFICATE-----\nMIIFake\n-----END CERTIFICATE-----\n" }]
    }
  }
}
mock_provider "google-beta" {}
mock_provider "kubernetes" {
  # Every module-managed Secret's metadata, so the values map's
  # existingSecret references resolve instead of leaving the whole
  # yamlencode() string unknown (the kubernetes provider's metadata
  # block mixes set and computed sub-fields, so the whole block needs a
  # full override, not name alone).
  override_resource {
    target          = kubernetes_namespace.n8n
    override_during = plan
    values          = { metadata = { generate_name = "", generation = 0, name = "n8n", resource_version = "1", uid = "00000000-0000-0000-0000-000000000000" } }
  }
  override_resource {
    target          = kubernetes_secret.n8n
    override_during = plan
    values          = { metadata = { generate_name = "", generation = 0, name = "n8n-core-secret", namespace = "n8n", resource_version = "1", uid = "00000000-0000-0000-0000-000000000000" } }
  }
  override_resource {
    target          = kubernetes_secret.n8n_db
    override_during = plan
    values          = { metadata = { generate_name = "", generation = 0, name = "n8n-db-secret", namespace = "n8n", resource_version = "1", uid = "00000000-0000-0000-0000-000000000000" } }
  }
  override_resource {
    target          = kubernetes_secret.n8n_license
    override_during = plan
    values          = { metadata = { generate_name = "", generation = 0, name = "n8n-license-secret", namespace = "n8n", resource_version = "1", uid = "00000000-0000-0000-0000-000000000000" } }
  }
  override_resource {
    target          = kubernetes_secret.n8n_redis
    override_during = plan
    values          = { metadata = { generate_name = "", generation = 0, name = "n8n-redis-secret", namespace = "n8n", resource_version = "1", uid = "00000000-0000-0000-0000-000000000000" } }
  }
  override_resource {
    target          = kubernetes_secret.n8n_redis_tls
    override_during = plan
    values          = { metadata = { generate_name = "", generation = 0, name = "n8n-redis-ca", namespace = "n8n", resource_version = "1", uid = "00000000-0000-0000-0000-000000000000" } }
  }
  override_resource {
    target          = kubernetes_secret.redis_auth
    override_during = plan
    values          = { metadata = { generate_name = "", generation = 0, name = "n8n-redis-auth", namespace = "n8n", resource_version = "1", uid = "00000000-0000-0000-0000-000000000000" } }
  }
  override_resource {
    target          = kubernetes_secret.n8n_s3
    override_during = plan
    values          = { metadata = { generate_name = "", generation = 0, name = "n8n-s3-secret", namespace = "n8n", resource_version = "1", uid = "00000000-0000-0000-0000-000000000000" } }
  }
  override_resource {
    target          = kubernetes_secret_v1.n8n_ca_bundle
    override_during = plan
    values          = { metadata = { generate_name = "", generation = 0, name = "n8n-ca-bundle", namespace = "n8n", resource_version = "1", uid = "00000000-0000-0000-0000-000000000000" } }
  }
  override_resource {
    target          = kubernetes_secret_v1.n8n_task_runner_token
    override_during = plan
    values          = { metadata = { generate_name = "", generation = 0, name = "n8n-task-runner-token", namespace = "n8n", resource_version = "1", uid = "00000000-0000-0000-0000-000000000000" } }
  }
}
mock_provider "kubectl" {}
mock_provider "helm" {}
mock_provider "random" {}
mock_provider "time" {}

variables {
  project_id           = "test-project"
  gcp_region           = "us-east4"
  friendly_name_prefix = "test"
  n8n_fqdn             = "n8n.test.example.com"
  n8n_license_key      = "test-license-key-not-real"
}

# Module defaults: multi-main, module-managed Cloud SQL, single-node
# Memorystore (no AUTH/TLS), GCS.
run "defaults" {
  command = plan
}

# n8n_main_hpa_min_replicas = 1 is the single-main path: the chart's top-level
# strategy key (Recreate) merges in, and the main HPA/PDB wiring changes.
run "single_main" {
  command = plan

  variables {
    n8n_main_hpa_min_replicas = 1
  }
}

# Every credential from a caller-managed Secret, and a caller-managed database
# (database.passwordSecret, secretRefs.existingSecret instead of the
# module-generated core Secret).
run "caller_managed_secrets_and_database" {
  command = plan

  variables {
    n8n_license_key               = null
    n8n_license_key_secret_ref    = { name = "caller-license" }
    existing_n8n_core_secret_name = "caller-core-secret"

    create_postgres_instance         = false
    n8n_database_host                = "10.9.8.7"
    n8n_database_password_secret_ref = { name = "caller-db-secret" }
  }
}

# Offline license certificate: rendered through env.shared as a secretKeyRef,
# not the chart's license block.
run "license_certificate" {
  command = plan

  variables {
    n8n_license_key             = null
    n8n_license_cert_secret_ref = { name = "caller-license-cert" }
  }
}

# Module-managed Memorystore with TLS and AUTH: redis.tls, redis.passwordSecret,
# the KEDA trigger auth metadata, and the checksum/redis-auth-token pod
# annotation. Also the optional queue-tuning knobs.
run "redis_tls_auth_and_queue_settings" {
  command = plan

  variables {
    redis_transit_encryption_enabled  = true
    redis_auth_enabled                = true
    redis_key_prefix                  = "n8n-prod"
    n8n_queue_worker_lock_duration    = 180000
    n8n_queue_worker_lock_renew_time  = 15000
    n8n_queue_worker_stalled_interval = 45000
  }
}

# Caller-managed Memorystore with a username and its own AUTH Secret.
run "external_redis" {
  command = plan

  variables {
    create_redis_instance     = false
    redis_host                = "redis.internal.example.com"
    redis_username            = "n8n"
    redis_password_secret_ref = { name = "caller-redis-secret" }
  }
}

# A production concurrency limit lands in env.worker. Pruning switched off
# rides along here, with the other execution settings.
run "execution_concurrency_limit" {
  command = plan

  variables {
    n8n_execution_concurrency_limit = 20
    n8n_pruning_enabled             = false
  }
}

# Task runner image overrides, a custom launcher config, and a task timeout
# (omitted from env.shared and env.taskRunner at its null default).
run "task_runners_customised" {
  command = plan

  variables {
    n8n_task_runners_enabled         = true
    n8n_task_runner_timeout          = 300
    n8n_task_runner_image_repository = "us-docker.pkg.dev/test-project/n8n/n8n-runners"
    n8n_task_runner_image_tag        = "3.4.1"
    n8n_task_runner_custom_config    = { config_map_name = "n8n-task-runners-custom" }
  }
}

run "task_runners_disabled" {
  command = plan

  variables {
    n8n_task_runners_enabled = false
  }
}

# Custom image and the pod-level options: image, pull secrets, pod DNS, extra
# volumes, extra env, a custom CA, credential overwrites, and a paused KEDA
# scaler.
run "custom_image_and_pod_options" {
  command = plan

  variables {
    n8n_image_repository       = "us-docker.pkg.dev/test-project/n8n/n8n"
    n8n_image_tag              = "3.4.1-mypackages"
    n8n_task_runner_image_tag  = "3.4.1"
    n8n_image_pull_secrets     = ["registry-creds"]
    n8n_custom_extensions_path = "/opt/n8n-nodes"
    n8n_dns_config = {
      options = [{ name = "ndots", value = "1" }]
    }
    n8n_extra_volumes = [
      {
        name       = "custom-nodes"
        config_map = { name = "n8n-custom-nodes", default_mode = "0644" }
      },
    ]
    n8n_extra_volume_mounts = [
      { name = "custom-nodes", mount_path = "/opt/n8n-nodes" },
    ]
    n8n_extra_env                        = [{ name = "N8N_HIRING_BANNER_ENABLED", value = "false" }]
    n8n_worker_extra_env                 = [{ name = "MY_WORKER_SETTING", value = "1" }]
    n8n_extra_ca_pem                     = "-----BEGIN CERTIFICATE-----\nMIAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA==\n-----END CERTIFICATE-----\n"
    n8n_credentials_overwrite_secret_ref = { name = "n8n-credentials-overwrite", key = "overwrites.json" }
    n8n_worker_keda_pause                = true
    n8n_worker_keda_paused_replica_count = 2
  }
}

# Telemetry and integrations that add env entries and Secret references.
run "observability_and_integrations" {
  command = plan

  variables {
    n8n_metrics_enabled              = true
    n8n_otel_enabled                 = true
    n8n_otel_exporter_otlp_endpoint  = "http://otel-collector.observability.svc.cluster.local:4318"
    n8n_otel_exporter_otlp_headers   = "authorization=Bearer test-token-not-real"
    n8n_log_streaming_managed_by_env = true
    n8n_log_streaming_destinations = [
      { type = "webhook", url = "https://hooks.example.com/n8n" },
    ]
    n8n_secret_manager_enabled    = true
    n8n_secret_manager_secret_ids = ["projects/test-project/secrets/n8n-smtp-password"]
  }
}

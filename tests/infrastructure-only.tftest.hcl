# Plan-time tests for create_kubernetes_resources = false (infrastructure-only
# mode): Terraform provisions Google Cloud resources only, makes no Kubernetes
# API call, and the operator installs the controllers and n8n from the module's
# outputs. Counterpart of terraform-aws-n8n#217 and terraform-azurerm-n8n#102.
#
# n8n_helm_values is a computed string (it reads attributes of resources that
# do not exist yet under the mock provider), so these assert on the plan-known
# locals and outputs around it. The byte-identity of the output and the
# release's own values, and the provider-less plan/apply, are verified by the
# live runs and the isolated-provider check described in
# openspec/changes/add-infrastructure-only-mode/design.md.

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
}
mock_provider "google-beta" {}
mock_provider "kubernetes" {}
mock_provider "kubectl" {}
mock_provider "helm" {}
mock_provider "random" {}
mock_provider "time" {}
mock_provider "tls" {}

variables {
  project_id                  = "test-project"
  gcp_region                  = "us-east4"
  friendly_name_prefix        = "test"
  n8n_fqdn                    = "n8n.test.example.com"
  create_kubernetes_resources = false
  n8n_license_key_secret_ref = {
    name = "operator-license"
    key  = "license-key"
  }
}

# ── No Kubernetes-API resource has an instance ────────────────────────────────

run "no_kubernetes_resource_is_planned" {
  command = plan

  # Every toggle that would otherwise create something in the cluster is set
  # on, to show create_kubernetes_resources overrides them.
  variables {
    install_keda                     = true
    create_pd_balanced_storage_class = true
    create_namespace                 = true
    n8n_webhook_hpa_enabled          = true
    n8n_webhook_pdb_enabled          = true
    n8n_worker_pdb_enabled           = true
    redis_exporter_enabled           = true
    create_ingress                   = true
    n8n_extra_ca_pem                 = null
  }

  assert {
    condition = (
      length(helm_release.n8n) == 0 &&
      length(kubernetes_namespace.n8n) == 0 &&
      length(kubernetes_secret.n8n) == 0 &&
      length(kubernetes_secret.n8n_license) == 0 &&
      length(kubernetes_secret.n8n_db) == 0 &&
      length(kubernetes_secret.n8n_redis_tls) == 0 &&
      length(kubernetes_secret.n8n_redis) == 0 &&
      length(kubernetes_secret.n8n_redis_username) == 0 &&
      length(kubernetes_secret_v1.n8n_ca_bundle) == 0 &&
      length(kubernetes_secret.n8n_s3) == 0 &&
      length(kubernetes_secret.redis_auth) == 0 &&
      length(kubernetes_secret_v1.n8n_task_runner_token) == 0 &&
      length(kubernetes_service_account_v1.n8n) == 0
    )
    error_message = "With create_kubernetes_resources = false the namespace, every Secret, the ServiceAccount and the Helm release must have no instance."
  }

  assert {
    condition = (
      length(random_password.task_runner_token) == 0 &&
      length(random_id.n8n_encryption_key) == 0 &&
      length(terraform_data.redis_auth_gate) == 0
    )
    error_message = "The module must generate no task-runner token and no encryption key in infrastructure-only mode."
  }

  assert {
    condition = (
      length(kubernetes_pod_disruption_budget_v1.n8n_webhook) == 0 &&
      length(kubernetes_pod_disruption_budget_v1.n8n_worker) == 0 &&
      length(kubernetes_horizontal_pod_autoscaler_v2.n8n_webhook) == 0 &&
      length(kubernetes_deployment_v1.redis_exporter) == 0 &&
      length(kubernetes_service_v1.redis_exporter) == 0
    )
    error_message = "The webhook HPA, both PodDisruptionBudgets and the Redis exporter must have no instance."
  }

  assert {
    condition = (
      length(kubernetes_ingress_v1.n8n) == 0 &&
      length(time_sleep.wait_for_lb_cleanup) == 0 &&
      length(kubectl_manifest.backendconfig) == 0 &&
      length(kubectl_manifest.frontendconfig) == 0 &&
      length(kubectl_manifest.managed_certificate) == 0 &&
      length(kubectl_manifest.redis_trigger_auth) == 0
    )
    error_message = "The Ingress, its custom resources, the KEDA TriggerAuthentication and the LB cleanup pause must have no instance."
  }

  assert {
    condition     = output.n8n_encryption_key == null
    error_message = "The module owns no encryption key in infrastructure-only mode."
  }

  assert {
    condition     = output.lb_ingress_ip == null && output.redis_exporter_service_name == null
    error_message = "Outputs that read a Kubernetes object must be null when the module creates none."
  }
}

# ── Google Cloud resources stay module-managed ────────────────────────────────

run "gcp_resources_and_ingress_frontend_stay_module_owned" {
  command = plan

  assert {
    condition     = length(google_compute_global_address.lb) == 1 && output.static_ip_name != null
    error_message = "The static IP does not depend on a Kubernetes object and must stay module-managed (create_ingress is not overridden)."
  }

  assert {
    condition     = length(google_container_cluster.n8n) == 1 && length(google_sql_database_instance.n8n) == 1 && length(google_redis_instance.n8n) == 1
    error_message = "GKE, Cloud SQL and Memorystore must still be created."
  }

  assert {
    condition     = google_service_account_iam_member.n8n_workload_identity.member == "serviceAccount:test-project.svc.id.goog[n8n/n8n]"
    error_message = "The Workload Identity binding must stay module-managed."
  }
}

run "create_ingress_false_still_drops_the_frontend" {
  command = plan

  variables {
    create_ingress = false
  }

  assert {
    condition     = length(google_compute_global_address.lb) == 0 && output.static_ip_name == null && output.n8n_backendconfig_manifest == null && output.n8n_frontendconfig_manifest == null && output.n8n_managed_certificate_manifest == null
    error_message = "create_ingress = false must still remove the static IP and null the manifest outputs."
  }
}

run "create_ingress_false_nulls_certificate_and_policy_names" {
  command = plan

  # A pre-shared certificate and an existing policy would each give a
  # non-null name with create_ingress = true; with it false both must be null.
  variables {
    create_ingress                   = false
    tls_mode                         = "self_signed"
    existing_cloud_armor_policy_name = "operator-policy"
  }

  assert {
    condition     = length(google_compute_ssl_certificate.n8n) == 0 && output.ssl_certificate_name == null && output.cloud_armor_policy_name == null
    error_message = "create_ingress = false must null the certificate and Cloud Armor policy names, even when the TLS and policy inputs would set them."
  }

  # Those two inputs are managed-ingress tuning, so the existing warning fires.
  expect_failures = [check.ingress_tuning_ignored_when_existing]
}

# ── Outputs for the operator-created Ingress and Secrets ──────────────────────
# The generated certificate name (name_prefix), the AUTH string and the server
# CA are unknown under mocks, so the positive runs pin them with
# override_resource (override_during = plan) and compare the public output.

run "operator_outputs_are_null_when_their_feature_is_off" {
  command = plan

  assert {
    condition     = output.ssl_certificate_name == null && output.cloud_armor_policy_name == null
    error_message = "With tls_mode = google_managed and no source restriction there is no pre-shared certificate and no Cloud Armor policy."
  }

  assert {
    condition     = nonsensitive(output.redis_auth_string) == null && output.redis_server_ca_pem == null
    error_message = "With Memorystore AUTH and in-transit encryption off there is no AUTH string and no server CA to hand to the operator."
  }
}

run "cloud_armor_policy_name_follows_the_module_policy" {
  command = plan

  variables {
    ingress_source_cidrs = ["203.0.113.0/24"]
  }

  assert {
    condition     = output.cloud_armor_policy_name == "test-n8n-armor" && output.cloud_armor_policy_name == google_compute_security_policy.n8n[0].name
    error_message = "cloud_armor_policy_name must name the module-created policy the BackendConfig attaches."
  }
}

run "cloud_armor_policy_name_follows_an_existing_policy" {
  command = plan

  variables {
    existing_cloud_armor_policy_name = "operator-policy"
  }

  assert {
    condition     = output.cloud_armor_policy_name == "operator-policy" && length(google_compute_security_policy.n8n) == 0
    error_message = "cloud_armor_policy_name must pass an existing policy name through without creating one."
  }
}

run "redis_auth_and_tls_outputs_read_the_managed_instance" {
  command = plan

  variables {
    redis_auth_enabled               = true
    redis_transit_encryption_enabled = true
  }

  override_resource {
    target          = google_redis_instance.n8n
    override_during = plan
    values = {
      host            = "10.1.2.4"
      port            = 6379
      auth_string     = "not-a-real-redis-auth-token-0123456789"
      server_ca_certs = [{ cert = "-----BEGIN CERTIFICATE-----\nMIIFakeRedisCA\n-----END CERTIFICATE-----\n" }]
    }
  }

  assert {
    condition     = nonsensitive(output.redis_auth_string) == "not-a-real-redis-auth-token-0123456789"
    error_message = "redis_auth_string must carry the managed Memorystore AUTH string."
  }

  assert {
    condition     = output.redis_server_ca_pem == "-----BEGIN CERTIFICATE-----\nMIIFakeRedisCA\n-----END CERTIFICATE-----\n"
    error_message = "redis_server_ca_pem must carry the managed Memorystore server CA."
  }
}

run "ssl_certificate_name_follows_the_pre_shared_certificate" {
  command = plan

  variables {
    tls_mode = "self_signed"
  }

  override_resource {
    target          = google_compute_ssl_certificate.n8n
    override_during = plan
    values          = { name = "test-n8n-cert-20260101000000000000000001" }
  }

  assert {
    condition     = output.ssl_certificate_name == "test-n8n-cert-20260101000000000000000001"
    error_message = "ssl_certificate_name must name the module-managed pre-shared certificate for the operator's Ingress annotation."
  }
}

# ── Inert inputs warn ─────────────────────────────────────────────────────────

run "ingress_annotations_warn_without_kubernetes_resources" {
  command = plan

  variables {
    ingress_annotations = { "example.com/owner" = "platform" }
  }

  expect_failures = [check.ingress_annotations_ignored_without_kubernetes_resources]
}

run "ingress_annotations_warning_is_single_with_create_ingress_false" {
  command = plan

  variables {
    create_ingress      = false
    ingress_annotations = { "example.com/owner" = "platform" }
  }

  # Only the existing create_ingress = false warning fires; the
  # infrastructure-only one is scoped to create_ingress = true.
  expect_failures = [check.ingress_annotations_ignored_when_existing]
}

run "default_mode_keeps_ingress_annotations_without_warning" {
  command = plan

  variables {
    create_kubernetes_resources = true
    n8n_license_key             = "test-license-key-not-real"
    n8n_license_key_secret_ref  = null
    ingress_annotations         = { "example.com/owner" = "platform" }
  }

  assert {
    condition     = one(kubernetes_ingress_v1.n8n).metadata[0].annotations["example.com/owner"] == "platform"
    error_message = "In the default mode the annotations must reach the module-managed Ingress, with no warning."
  }
}

# ── Restore or clone: the operator supplies the original encryption key ───────
# These prove when the warning fires and clears. terraform test cannot assert a
# check's message text, so the infra-mode wording is reviewed, not tested.

run "restore_warns_the_operator_to_reuse_the_original_key" {
  command = plan

  variables {
    postgres_clone_source_instance_name = "source-instance"
  }

  override_data {
    target = data.google_sql_database_instance.restore_source
    values = {
      database_version = "POSTGRES_16"
    }
  }

  # The module generates no key in this mode, so the warning must still fire:
  # the operator-created core Secret has to carry the original key.
  expect_failures = [check.postgres_restore_without_encryption_key_continuity]
}

run "restore_warning_clears_with_an_acknowledged_core_secret" {
  command = plan

  variables {
    postgres_clone_source_instance_name = "source-instance"
    existing_n8n_core_secret_name       = "restored-core"
  }

  override_data {
    target = data.google_sql_database_instance.restore_source
    values = {
      database_version = "POSTGRES_16"
    }
  }

  assert {
    condition     = local.effective_core_secret_name == "restored-core"
    error_message = "Naming the operator's core Secret must point the values at it and clear the warning."
  }
}

# ── Names the operator must use ───────────────────────────────────────────────

run "secret_names_are_constants_not_resource_attributes" {
  command = plan

  variables {
    redis_auth_enabled               = true
    redis_transit_encryption_enabled = true
  }

  assert {
    condition = (
      local.effective_core_secret_name == "n8n-enterprise-secrets" &&
      local.effective_db_password_secret_name == "n8n-enterprise-db-secret" &&
      nonsensitive(local.effective_redis_password_secret_name) == "n8n-redis-auth-secret" &&
      nonsensitive(local.effective_license_secret_name) == "operator-license"
    )
    error_message = "The Helm values must reference the documented Secret names whether or not the module creates them; a *_secret_ref still replaces its name."
  }

  assert {
    condition     = output.n8n_secret_names.task_runner_token == "n8n-task-runner-token" && output.n8n_secret_names.redis_tls == "n8n-redis-tls-secret" && output.n8n_secret_names.s3 == "n8n-s3-secret"
    error_message = "n8n_secret_names must publish the names the operator creates."
  }

  assert {
    condition     = output.n8n_chart_version == var.n8n_chart_version && output.n8n_chart_repository == var.n8n_chart_repository
    error_message = "The chart repository and version outputs must match the inputs the values were rendered for."
  }
}

run "manifest_outputs_are_plan_known_yaml" {
  command = plan

  variables {
    redis_auth_enabled               = true
    redis_transit_encryption_enabled = true
  }

  # yamlencode quotes every key and string, so match the quoted form.
  assert {
    condition = (
      strcontains(output.n8n_backendconfig_manifest, "\"kind\": \"BackendConfig\"") &&
      strcontains(output.n8n_backendconfig_manifest, "\"name\": \"n8n-backendconfig\"") &&
      strcontains(output.n8n_frontendconfig_manifest, "\"kind\": \"FrontendConfig\"") &&
      strcontains(output.n8n_managed_certificate_manifest, "\"kind\": \"ManagedCertificate\"") &&
      strcontains(output.n8n_managed_certificate_manifest, "\"n8n.test.example.com\"")
    )
    error_message = "The CRD manifest outputs must carry the same objects the module would apply."
  }

  assert {
    condition     = strcontains(nonsensitive(output.n8n_keda_trigger_authentication_manifest), "\"name\": \"n8n-redis-auth-secret\"") && strcontains(nonsensitive(output.n8n_keda_trigger_authentication_manifest), "\"name\": \"n8n-redis-tls-secret\"")
    error_message = "The TriggerAuthentication manifest must reference the operator-created Redis Secrets by their documented names."
  }
}

run "username_only_external_redis_publishes_the_trigger_authentication" {
  command = plan

  variables {
    create_redis_instance = false
    redis_host            = "10.1.2.3"
    redis_username        = "n8n"
    redis_tls_enabled     = false
  }

  assert {
    condition = (
      output.n8n_keda_trigger_authentication_manifest != null &&
      strcontains(nonsensitive(output.n8n_keda_trigger_authentication_manifest), "\"name\": \"n8n-redis-username-secret\"") &&
      !strcontains(nonsensitive(output.n8n_keda_trigger_authentication_manifest), "\"parameter\": \"password\"")
    )
    error_message = "A username-only external Redis must publish a TriggerAuthentication that references the operator-created username Secret."
  }

  assert {
    condition     = length(kubectl_manifest.redis_trigger_auth) == 0 && length(kubernetes_secret.n8n_redis_username) == 0
    error_message = "Infrastructure-only mode must still create neither the TriggerAuthentication nor the username Secret."
  }
}

run "manifest_matches_the_applied_manifest_in_the_default_mode" {
  command = plan

  variables {
    create_kubernetes_resources = true
    n8n_license_key             = "test-license-key-not-real"
    n8n_license_key_secret_ref  = null
  }

  assert {
    condition = (
      kubectl_manifest.backendconfig[0].yaml_body == output.n8n_backendconfig_manifest &&
      kubectl_manifest.frontendconfig[0].yaml_body == output.n8n_frontendconfig_manifest &&
      kubectl_manifest.managed_certificate[0].yaml_body == output.n8n_managed_certificate_manifest
    )
    error_message = "The manifest outputs must be byte-identical to what kubectl_manifest applies."
  }

  assert {
    condition     = length(helm_release.n8n) == 1 && length(kubernetes_secret_v1.n8n_task_runner_token) == 1 && length(random_password.task_runner_token) == 1
    error_message = "The default mode must keep creating the release and the task-runner token."
  }
}

# ── ServiceAccount and Workload Identity ──────────────────────────────────────

run "pull_secrets_leave_the_service_account_to_the_operator" {
  command = plan

  variables {
    n8n_image_pull_secrets = ["registry-credentials"]
    n8n_image_repository   = "registry.example.com/n8n"
    n8n_image_tag          = "3.5.2"

    n8n_task_runner_image_tag = "3.5.2"
  }

  assert {
    condition     = length(kubernetes_service_account_v1.n8n) == 0
    error_message = "The module must not create the ServiceAccount in infrastructure-only mode."
  }

  assert {
    condition     = output.n8n_service_account_name == "n8n-pull"
    error_message = "n8n_service_account_name must tell the operator which account to create."
  }

  assert {
    condition     = google_service_account_iam_member.n8n_workload_identity.member == "serviceAccount:test-project.svc.id.goog[n8n/n8n-pull]"
    error_message = "The Workload Identity binding must keep following the effective account name."
  }
}

# ── License: no input required, at most one reference ─────────────────────────
# Same rule as terraform-aws-n8n and terraform-azurerm-n8n: in this mode the
# values fall back to the built-in license Secret, which the operator creates.

run "no_license_input_names_the_built_in_secret" {
  command = plan

  variables {
    n8n_license_key_secret_ref = null
  }

  assert {
    condition = (
      nonsensitive(local.effective_license_secret_name) == "n8n-license-secret" &&
      nonsensitive(local.effective_license_secret_key) == "license-key" &&
      nonsensitive(local.n8n_license_values.existingSecret.name) == output.n8n_secret_names.license
    )
    error_message = "With no license input the Helm values must reference the built-in n8n-license-secret / license-key, the name n8n_secret_names publishes."
  }
}

run "license_cert_reference_alone_is_accepted" {
  command = plan

  variables {
    n8n_license_key_secret_ref  = null
    n8n_license_cert_secret_ref = { name = "operator-license-cert" }
  }

  assert {
    condition     = nonsensitive(local.effective_license_secret_name) == null && !nonsensitive(contains(keys(local.n8n_license_values), "existingSecret"))
    error_message = "The offline-certificate path must not fall back to the built-in activation-key Secret."
  }
}

run "both_license_references_are_rejected" {
  command = plan

  variables {
    n8n_license_cert_secret_ref = { name = "operator-license-cert" }
  }

  expect_failures = [var.n8n_license_key_secret_ref]
}

run "default_mode_still_requires_a_license_input" {
  command = plan

  variables {
    create_kubernetes_resources = true
    n8n_license_key_secret_ref  = null
  }

  expect_failures = [var.n8n_license_key_secret_ref]
}

# ── Literal credentials are rejected ──────────────────────────────────────────

run "literal_license_key_is_rejected" {
  command = plan

  variables {
    n8n_license_key            = "test-license-key-not-real"
    n8n_license_key_secret_ref = null
  }

  expect_failures = [var.create_kubernetes_resources]
}

run "literal_encryption_key_is_rejected" {
  command = plan

  variables {
    n8n_encryption_key = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
  }

  expect_failures = [var.create_kubernetes_resources]
}

run "literal_redis_password_is_rejected" {
  command = plan

  variables {
    create_redis_instance = false
    redis_host            = "10.1.2.3"
    redis_password        = "external-redis-password"
  }

  expect_failures = [var.create_kubernetes_resources]
}

run "literal_database_password_is_rejected" {
  command = plan

  variables {
    create_postgres_instance = false
    n8n_database_host        = "10.9.8.7"
    n8n_database_password    = "external-db-password"
  }

  expect_failures = [var.create_kubernetes_resources]
}

run "literal_hmac_secret_is_rejected" {
  command = plan

  variables {
    create_gcs_bucket              = false
    existing_gcs_bucket_name       = "existing-bucket"
    gcs_hmac_service_account_email = "byo-hmac@test-project.iam.gserviceaccount.com"
    gcs_hmac_access_id             = "GOOG1EXAMPLEACCESSID"
    gcs_hmac_secret                = "byo-hmac-secret"
  }

  expect_failures = [var.create_kubernetes_resources]
}

run "ignored_literals_on_module_managed_paths_are_accepted" {
  command = plan

  # With managed Cloud SQL and Memorystore, redis_password and
  # n8n_database_password are ignored inputs: they never reach a Secret, so
  # the mode has nothing to reject. The module's existing ignored-input
  # checks still warn about them, as in the default mode.
  variables {
    redis_password        = "ignored-on-managed-redis"
    n8n_database_password = "ignored-on-managed-postgres"
  }

  expect_failures = [
    check.postgres_host_and_password_ignored_when_managed,
    check.redis_external_settings_ignored_when_managed,
  ]
}

run "secret_references_remain_accepted" {
  command = plan

  variables {
    create_postgres_instance = false
    n8n_database_host        = "10.9.8.7"
    n8n_database_password_secret_ref = {
      name = "external-db-credentials"
    }

    create_redis_instance = false
    redis_host            = "10.1.2.3"
    redis_password_secret_ref = {
      name = "external-redis-credentials"
    }

    create_gcs_bucket              = false
    existing_gcs_bucket_name       = "existing-bucket"
    gcs_hmac_service_account_email = "byo-hmac@test-project.iam.gserviceaccount.com"
    gcs_hmac_access_id             = "GOOG1EXAMPLEACCESSID"
    gcs_hmac_secret_name           = "existing-hmac-secret"
  }

  assert {
    condition     = local.effective_db_password_secret_name == "external-db-credentials" && local.effective_redis_password_secret_name == "external-redis-credentials" && local.s3_secret_name == "existing-hmac-secret"
    error_message = "Every *_secret_ref must keep replacing the matching Secret name in infrastructure-only mode."
  }
}

# ── Twin preconditions on the n8n_helm_values output ──────────────────────────
# helm_release.n8n has no instance in this mode, so the output carries its two
# preconditions. Each is checked on its own.

run "image_below_3_fails_on_the_values_output" {
  command = plan

  variables {
    n8n_image_tag = "2.44.5"
  }

  expect_failures = [output.n8n_helm_values]
}

run "custom_image_runner_tag_below_3_fails_on_the_values_output" {
  command = plan

  variables {
    n8n_image_repository      = "registry.example.com/n8n"
    n8n_image_tag             = "mypackages"
    n8n_task_runner_image_tag = "2.44.5"
  }

  expect_failures = [output.n8n_helm_values]
}

run "image_3_x_passes_the_values_output" {
  command = plan

  variables {
    n8n_image_tag = "3.5.2"
  }

  assert {
    condition     = local.n8n_image_ok_for_chart_2
    error_message = "An n8n 3.x image must pass the chart 2.x image rule."
  }
}

run "worker_pools_on_a_numbered_chart_fail_on_the_values_output" {
  command = plan

  variables {
    n8n_worker_pools = [
      { name = "heavy" },
    ]
  }

  expect_failures = [output.n8n_helm_values]
}

run "default_mode_reports_the_image_rule_on_the_release_only" {
  command = plan

  variables {
    create_kubernetes_resources = true
    n8n_license_key             = "test-license-key-not-real"
    n8n_license_key_secret_ref  = null
    n8n_image_tag               = "2.44.5"
  }

  # The output's twin applies only without a release; expecting just the
  # release here fails the run if the output also reported the failure.
  expect_failures = [helm_release.n8n]
}

# ── Gaps found comparing with the AWS and Azure modes ─────────────────────────

run "operator_owned_keda_needs_no_attestation" {
  command = plan

  # The operator owns KEDA by construction, so the existing-KEDA attestation
  # that the default mode demands is waived (Azure parity).
  variables {
    install_keda            = false
    n8n_worker_keda_enabled = true
  }

  assert {
    condition     = length(helm_release.n8n) == 0
    error_message = "install_keda = false with worker KEDA and no attestation must plan in infrastructure-only mode."
  }
}

run "keda_attestation_warns_without_kubernetes_resources" {
  command = plan

  variables {
    install_keda                            = false
    n8n_worker_keda_enabled                 = true
    existing_keda_prerequisites_attestation = true
  }

  # Accepted (the validation is waived in this mode), but flagged as ignored.
  expect_failures = [check.keda_attestation_ignored_without_kubernetes_resources]
}

run "default_mode_attestation_raises_no_infra_warning" {
  command = plan

  variables {
    create_kubernetes_resources             = true
    n8n_license_key                         = "test-license-key-not-real"
    n8n_license_key_secret_ref              = null
    install_keda                            = false
    n8n_worker_keda_enabled                 = true
    existing_keda_prerequisites_attestation = true
  }

  # No expect_failures: an unexpected check warning would fail this run.
  assert {
    condition     = length(helm_release.n8n) == 1
    error_message = "In the default mode a true attestation with install_keda = false is the supported path and must plan with no warning."
  }
}

run "default_mode_still_requires_the_keda_attestation" {
  command = plan

  variables {
    create_kubernetes_resources = true
    n8n_license_key             = "test-license-key-not-real"
    n8n_license_key_secret_ref  = null
    install_keda                = false
    n8n_worker_keda_enabled     = true
  }

  expect_failures = [var.existing_keda_prerequisites_attestation]
}

run "extra_ca_pem_is_published_for_the_operator_secret" {
  command = plan

  variables {
    n8n_extra_ca_pem = "-----BEGIN CERTIFICATE-----\nMIIBproxycaA\n-----END CERTIFICATE-----\n"
  }

  assert {
    condition     = nonsensitive(output.n8n_ca_bundle_pem) != null && output.n8n_secret_names.ca_bundle == "n8n-ca-bundle-secret"
    error_message = "With n8n_extra_ca_pem set, n8n_ca_bundle_pem must carry the PEM and n8n_secret_names the Secret to create."
  }
}

run "existing_cluster_plans_without_kubernetes_access" {
  command = plan

  variables {
    create_gke                             = false
    existing_gke_cluster_name              = "shared-cluster"
    existing_gke_prerequisites_attestation = true
    existing_gke_workload_identity_pool    = "other-project.svc.id.goog"
  }

  assert {
    condition     = length(helm_release.n8n) == 0 && length(kubernetes_namespace.n8n) == 0 && length(google_container_cluster.n8n) == 0
    error_message = "On an existing cluster the mode must still create no Kubernetes object and no cluster."
  }
}

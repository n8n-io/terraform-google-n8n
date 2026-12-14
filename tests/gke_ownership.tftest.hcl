# Plan-time tests for the section 3 GKE ownership: count-gating the cluster,
# node pool, node service account, and node IAM (create_gke), the existing-GKE
# data lookup and its observable compatibility postconditions, and the
# ownership-neutral effective GKE locals/outputs each path resolves to.

# mock_data "google_container_cluster" defaults to a compatible cluster
# (VPC-native, Workload Identity enabled, same-project pool); individual runs
# use override_data to exercise the incompatible-cluster postconditions.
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

variables {
  project_id           = "test-project"
  gcp_region           = "us-east4"
  friendly_name_prefix = "test"
  n8n_fqdn             = "n8n.test.example.com"
  n8n_license_key      = "test-license-key-not-real"
}

# ── Defaults create every managed GKE resource ────────────────────────────────

run "defaults_create_managed_gke_resources" {
  command = plan

  assert {
    condition     = length(google_container_cluster.n8n) == 1
    error_message = "create_gke defaults to true and must create the GKE cluster."
  }

  assert {
    condition     = length(google_container_node_pool.n8n) == 1
    error_message = "create_gke defaults to true and must create the node pool."
  }

  assert {
    condition     = length(google_service_account.nodes) == 1
    error_message = "create_gke defaults to true and must create the node service account."
  }

  assert {
    condition     = length(google_project_iam_member.nodes) == 5
    error_message = "create_gke defaults to true and must create the node IAM bindings."
  }

  assert {
    condition     = length(data.google_container_cluster.existing) == 0
    error_message = "create_gke defaults to true and must not read an existing cluster."
  }

  # Explicit GKE hardening defaults curated for this change's Checkov
  # baseline (see the security baseline report): client-certificate auth
  # disabled, intranode visibility on, Dataplane V2 with the legacy
  # network-policy add-on left off, and the GKE metadata server plus
  # Shielded-node Secure Boot/Integrity Monitoring on the managed node pool.
  assert {
    condition     = google_container_cluster.n8n[0].master_auth[0].client_certificate_config[0].issue_client_certificate == false
    error_message = "Client certificate authentication must stay disabled."
  }

  assert {
    condition     = google_container_cluster.n8n[0].enable_intranode_visibility == true
    error_message = "Intranode visibility must be enabled."
  }

  assert {
    condition     = google_container_cluster.n8n[0].datapath_provider == "ADVANCED_DATAPATH"
    error_message = "Dataplane V2 must be enabled."
  }

  assert {
    condition     = google_container_cluster.n8n[0].network_policy[0].enabled == false
    error_message = "The legacy Calico network-policy add-on must stay disabled alongside Dataplane V2."
  }

  assert {
    condition     = google_container_node_pool.n8n[0].node_config[0].workload_metadata_config[0].mode == "GKE_METADATA"
    error_message = "The managed node pool must enable the GKE metadata server; the no-default-pool cluster shape has no cluster-level node_config, so this is the only place it is set."
  }

  assert {
    condition     = google_container_node_pool.n8n[0].node_config[0].shielded_instance_config[0].enable_secure_boot == true && google_container_node_pool.n8n[0].node_config[0].shielded_instance_config[0].enable_integrity_monitoring == true
    error_message = "The managed node pool must enable Secure Boot and Integrity Monitoring."
  }

  # The default channel (STABLE) with no gke_min_master_version takes the
  # legacy shape: STABLE's default version was below 1.36.4-gke.1469000
  # when checked (see local.gke_no_default_pool in gke.tf).
  assert {
    condition     = google_container_cluster.n8n[0].remove_default_node_pool == true && google_container_cluster.n8n[0].initial_node_count == 1
    error_message = "The default STABLE channel with no gke_min_master_version must use the legacy shape: remove_default_node_pool = true and initial_node_count = 1."
  }

  assert {
    condition     = google_container_cluster.n8n[0].node_config[0].workload_metadata_config[0].mode == "GKE_METADATA" && google_container_cluster.n8n[0].node_config[0].shielded_instance_config[0].enable_secure_boot == true && google_container_cluster.n8n[0].node_config[0].shielded_instance_config[0].enable_integrity_monitoring == true
    error_message = "The legacy shape's cluster-level node_config must mirror the managed node pool: GKE metadata server, Secure Boot, and Integrity Monitoring."
  }
}

# ── Default node pool shape (n8n-io/terraform-google-n8n#55) ──────────────────
# local.gke_no_default_pool picks between creating the cluster without a
# default node pool (new shape: remove_default_node_pool, initial_node_count,
# and node_config all omitted) and the legacy create-then-delete shape. An
# explicit gke_min_master_version decides on every channel, because the
# provider sends it as the cluster's initial version; only an empty, null,
# or "-" value falls back to the channel default. Each run below covers one
# row of that rule.

run "gke_new_shape_for_regular_channel_default_version" {
  command = plan

  variables {
    gke_release_channel = "REGULAR"
  }

  assert {
    condition     = google_container_cluster.n8n[0].remove_default_node_pool == null && google_container_cluster.n8n[0].initial_node_count == null && length(google_container_cluster.n8n[0].node_config) == 0
    error_message = "REGULAR with no gke_min_master_version must create the cluster without a default node pool."
  }
}

run "gke_new_shape_for_rapid_channel_default_version" {
  command = plan

  variables {
    gke_release_channel = "RAPID"
  }

  assert {
    condition     = google_container_cluster.n8n[0].remove_default_node_pool == null && google_container_cluster.n8n[0].initial_node_count == null && length(google_container_cluster.n8n[0].node_config) == 0
    error_message = "RAPID with no gke_min_master_version must create the cluster without a default node pool."
  }
}

run "gke_new_shape_for_extended_channel_default_version" {
  command = plan

  variables {
    gke_release_channel = "EXTENDED"
  }

  assert {
    condition     = google_container_cluster.n8n[0].remove_default_node_pool == null && google_container_cluster.n8n[0].initial_node_count == null && length(google_container_cluster.n8n[0].node_config) == 0
    error_message = "EXTENDED with no gke_min_master_version must create the cluster without a default node pool."
  }
}

run "gke_new_shape_for_regular_channel_with_default_alias" {
  command = plan

  # "-" is GKE's alias for the default version, so the channel decides.
  variables {
    gke_release_channel    = "REGULAR"
    gke_min_master_version = "-"
  }

  assert {
    condition     = google_container_cluster.n8n[0].remove_default_node_pool == null && google_container_cluster.n8n[0].initial_node_count == null
    error_message = "REGULAR with gke_min_master_version = \"-\" must create the cluster without a default node pool."
  }
}

run "gke_new_shape_for_regular_channel_with_null_version" {
  command = plan

  # null behaves like "": the channel decides.
  variables {
    gke_release_channel    = "REGULAR"
    gke_min_master_version = null
  }

  assert {
    condition     = google_container_cluster.n8n[0].remove_default_node_pool == null && google_container_cluster.n8n[0].initial_node_count == null
    error_message = "REGULAR with gke_min_master_version = null must create the cluster without a default node pool."
  }
}

run "gke_legacy_shape_for_regular_channel_with_version_below_floor" {
  command = plan

  # Regression test: the provider sends min_master_version as the initial
  # cluster version, so REGULAR pinned to a 1.35 prefix creates a 1.35
  # cluster, which cannot be created without a default node pool.
  variables {
    gke_release_channel    = "REGULAR"
    gke_min_master_version = "1.35"
  }

  assert {
    condition     = google_container_cluster.n8n[0].remove_default_node_pool == true && google_container_cluster.n8n[0].initial_node_count == 1 && google_container_cluster.n8n[0].node_config[0].workload_metadata_config[0].mode == "GKE_METADATA"
    error_message = "REGULAR with a gke_min_master_version below the floor must use the legacy shape."
  }
}

run "gke_legacy_shape_for_rapid_channel_with_build_below_floor" {
  command = plan

  variables {
    gke_release_channel    = "RAPID"
    gke_min_master_version = "1.36.4-gke.1000000"
  }

  assert {
    condition     = google_container_cluster.n8n[0].remove_default_node_pool == true && google_container_cluster.n8n[0].initial_node_count == 1
    error_message = "RAPID with a 1.36.4 build below 1469000 must use the legacy shape."
  }
}

run "gke_legacy_shape_for_regular_channel_with_latest_alias" {
  command = plan

  # "latest" cannot be checked against the floor at plan time, so it takes
  # the legacy shape, which works on every version.
  variables {
    gke_release_channel    = "REGULAR"
    gke_min_master_version = "latest"
  }

  assert {
    condition     = google_container_cluster.n8n[0].remove_default_node_pool == true && google_container_cluster.n8n[0].initial_node_count == 1
    error_message = "gke_min_master_version = \"latest\" must use the legacy shape."
  }
}

run "gke_legacy_shape_for_stable_channel_with_bare_minor_prefix" {
  command = plan

  # "1.36" can resolve to a 1.36 patch below the floor.
  variables {
    gke_release_channel    = "STABLE"
    gke_min_master_version = "1.36"
  }

  assert {
    condition     = google_container_cluster.n8n[0].remove_default_node_pool == true && google_container_cluster.n8n[0].initial_node_count == 1
    error_message = "A bare 1.36 prefix must use the legacy shape."
  }
}

run "gke_legacy_shape_for_stable_channel_with_bare_patch_prefix" {
  command = plan

  # "1.36.4" can resolve to a build below the floor.
  variables {
    gke_release_channel    = "STABLE"
    gke_min_master_version = "1.36.4"
  }

  assert {
    condition     = google_container_cluster.n8n[0].remove_default_node_pool == true && google_container_cluster.n8n[0].initial_node_count == 1
    error_message = "A bare 1.36.4 prefix (no build) must use the legacy shape."
  }
}

run "gke_new_shape_for_stable_channel_with_version_at_floor" {
  command = plan

  variables {
    gke_release_channel    = "STABLE"
    gke_min_master_version = "1.36.4-gke.1469000"
  }

  assert {
    condition     = google_container_cluster.n8n[0].remove_default_node_pool == null && google_container_cluster.n8n[0].initial_node_count == null && length(google_container_cluster.n8n[0].node_config) == 0
    error_message = "STABLE with gke_min_master_version exactly at the floor must create the cluster without a default node pool."
  }
}

run "gke_new_shape_for_regular_channel_with_version_at_floor" {
  command = plan

  variables {
    gke_release_channel    = "REGULAR"
    gke_min_master_version = "1.36.4-gke.1469000"
  }

  assert {
    condition     = google_container_cluster.n8n[0].remove_default_node_pool == null && google_container_cluster.n8n[0].initial_node_count == null
    error_message = "REGULAR with gke_min_master_version exactly at the floor must create the cluster without a default node pool."
  }
}

run "gke_new_shape_for_stable_channel_with_higher_patch_prefix" {
  command = plan

  # Every 1.36.5 build is above 1.36.4-gke.1469000.
  variables {
    gke_release_channel    = "STABLE"
    gke_min_master_version = "1.36.5"
  }

  assert {
    condition     = google_container_cluster.n8n[0].remove_default_node_pool == null && google_container_cluster.n8n[0].initial_node_count == null
    error_message = "A 1.36.5 prefix must create the cluster without a default node pool."
  }
}

run "gke_new_shape_for_extended_channel_with_higher_minor_prefix" {
  command = plan

  # Every 1.37 version is above the floor.
  variables {
    gke_release_channel    = "EXTENDED"
    gke_min_master_version = "1.37"
  }

  assert {
    condition     = google_container_cluster.n8n[0].remove_default_node_pool == null && google_container_cluster.n8n[0].initial_node_count == null
    error_message = "A 1.37 prefix must create the cluster without a default node pool."
  }
}

# ── Existing GKE creates no cluster-only resources ────────────────────────────

run "existing_gke_creates_no_cluster_resources" {
  command = plan

  variables {
    create_gke                             = false
    existing_gke_cluster_name              = "shared-cluster"
    existing_gke_prerequisites_attestation = true
  }

  assert {
    condition     = length(google_container_cluster.n8n) == 0
    error_message = "create_gke = false must not create a GKE cluster."
  }

  assert {
    condition     = length(google_container_node_pool.n8n) == 0
    error_message = "create_gke = false must not create a node pool."
  }

  assert {
    condition     = length(google_service_account.nodes) == 0
    error_message = "create_gke = false must not create a node service account."
  }

  assert {
    condition     = length(google_project_iam_member.nodes) == 0
    error_message = "create_gke = false must not create node IAM bindings."
  }

  assert {
    condition     = length(data.google_container_cluster.existing) == 1
    error_message = "create_gke = false must read the existing cluster."
  }

  assert {
    condition     = output.gke_cluster_name == "shared-cluster"
    error_message = "gke_cluster_name should resolve to existing_gke_cluster_name."
  }

  assert {
    condition     = output.gke_cluster_endpoint == "10.0.0.2"
    error_message = "gke_cluster_endpoint should resolve to the existing cluster's endpoint."
  }

  assert {
    condition     = output.gke_cluster_ca_certificate == "ZmFrZS1jYQ=="
    error_message = "gke_cluster_ca_certificate should resolve to the existing cluster's CA."
  }

  assert {
    condition     = output.workload_identity_pool == "test-project.svc.id.goog"
    error_message = "workload_identity_pool should resolve to the existing cluster's observed pool."
  }
}

# ── Existing GKE with a cross-project Workload Identity pool ─────────────────

run "existing_gke_cross_project_pool_requires_explicit_override" {
  command = plan

  variables {
    create_gke                             = false
    existing_gke_cluster_name              = "shared-cluster"
    existing_gke_prerequisites_attestation = true
  }

  override_data {
    target = data.google_container_cluster.existing
    values = {
      endpoint        = "10.0.0.2"
      networking_mode = "VPC_NATIVE"
      master_auth = [{
        client_certificate        = ""
        client_certificate_config = []
        client_key                = ""
        cluster_ca_certificate    = "ZmFrZS1jYQ=="
      }]
      workload_identity_config = [{ workload_pool = "other-project.svc.id.goog" }]
    }
  }

  expect_failures = [data.google_container_cluster.existing]
}

run "existing_gke_cross_project_pool_accepted_with_override" {
  command = plan

  variables {
    create_gke                             = false
    existing_gke_cluster_name              = "shared-cluster"
    existing_gke_prerequisites_attestation = true
    existing_gke_workload_identity_pool    = "other-project.svc.id.goog"
  }

  override_data {
    target = data.google_container_cluster.existing
    values = {
      endpoint        = "10.0.0.2"
      networking_mode = "VPC_NATIVE"
      master_auth = [{
        client_certificate        = ""
        client_certificate_config = []
        client_key                = ""
        cluster_ca_certificate    = "ZmFrZS1jYQ=="
      }]
      workload_identity_config = [{ workload_pool = "other-project.svc.id.goog" }]
    }
  }

  assert {
    condition     = output.workload_identity_pool == "other-project.svc.id.goog"
    error_message = "workload_identity_pool should track the explicit cross-project override."
  }
}

# ── Existing GKE with an incompatible networking mode fails the plan ─────────

run "existing_gke_non_vpc_native_fails" {
  command = plan

  variables {
    create_gke                             = false
    existing_gke_cluster_name              = "shared-cluster"
    existing_gke_prerequisites_attestation = true
  }

  override_data {
    target = data.google_container_cluster.existing
    values = {
      endpoint        = "10.0.0.2"
      networking_mode = "ROUTES"
      master_auth = [{
        client_certificate        = ""
        client_certificate_config = []
        client_key                = ""
        cluster_ca_certificate    = "ZmFrZS1jYQ=="
      }]
      workload_identity_config = [{ workload_pool = "test-project.svc.id.goog" }]
    }
  }

  expect_failures = [data.google_container_cluster.existing]
}

# ── Existing GKE without Workload Identity enabled fails the plan ────────────

run "existing_gke_without_workload_identity_fails" {
  command = plan

  variables {
    create_gke                             = false
    existing_gke_cluster_name              = "shared-cluster"
    existing_gke_prerequisites_attestation = true
  }

  override_data {
    target = data.google_container_cluster.existing
    values = {
      endpoint        = "10.0.0.2"
      networking_mode = "VPC_NATIVE"
      master_auth = [{
        client_certificate        = ""
        client_certificate_config = []
        client_key                = ""
        cluster_ca_certificate    = "ZmFrZS1jYQ=="
      }]
      workload_identity_config = []
    }
  }

  expect_failures = [data.google_container_cluster.existing]
}

# ── Managed GKE ignores existing-cluster references ───────────────────────────
# Regression: a stray existing_gke_workload_identity_pool set while the module
# manages the cluster must never rewrite the Workload Identity binding; the
# managed branch is pinned to this project's own pool (locals.tf). The
# ignored-input check fires as a warning and must be listed in
# expect_failures (see AGENTS.md), while the asserts prove the pool and the
# IAM binding member stay on the managed cluster's own pool.

run "managed_gke_ignores_existing_workload_identity_pool" {
  command = plan

  variables {
    existing_gke_workload_identity_pool = "other-project.svc.id.goog"
  }

  assert {
    condition     = output.workload_identity_pool == "test-project.svc.id.goog"
    error_message = "workload_identity_pool must stay on the managed cluster's own pool; existing_gke_workload_identity_pool is ignored when create_gke = true."
  }

  assert {
    condition     = google_service_account_iam_member.n8n_workload_identity.member == "serviceAccount:test-project.svc.id.goog[n8n/n8n]"
    error_message = "The Workload Identity binding member must use the managed cluster's own pool, not the ignored existing_gke_workload_identity_pool."
  }

  expect_failures = [check.gke_references_ignored_when_managed]
}

# The new opposite-path diagnostic itself: any existing-cluster reference set
# while create_gke = true warns (and only warns; the ignored inputs change
# nothing).

run "gke_references_ignored_when_managed_triggers_warning" {
  command = plan

  variables {
    existing_gke_cluster_name              = "shared-cluster"
    existing_gke_prerequisites_attestation = true
  }

  assert {
    condition     = length(data.google_container_cluster.existing) == 0
    error_message = "create_gke = true must not read the (ignored) existing cluster reference."
  }

  expect_failures = [check.gke_references_ignored_when_managed]
}

# ── Application-layer Secrets Encryption (Cloud KMS) ──────────────────────────

# These mock plans start from empty state, so they cannot prove the update
# paths that matter for existing clusters: no add-on config in state to an
# explicit enabled = false (expected: no diff, the provider stores
# [{enabled = false}]), add-on true to false (expected: in-place disable),
# and an encrypted cluster with both GKE key inputs cleared (expected: no
# diff, database_encryption is Optional+Computed). The module-created key's
# gke_kms_key_id value is also unknown at plan time under mocks. Verify these
# with a real plan against a live cluster, then confirm
# `terraform plan -detailed-exitcode` returns 0 after each apply.

run "defaults_omit_database_encryption_and_secret_manager_addon" {
  command = plan

  assert {
    condition     = length(google_container_cluster.n8n[0].database_encryption) == 0
    error_message = "database_encryption must not render on the default plan."
  }

  # secret_manager_config always renders, so setting the input back to false
  # sends enabled = false to GKE instead of no add-on config at all.
  assert {
    condition = (
      length(google_container_cluster.n8n[0].secret_manager_config) == 1 &&
      google_container_cluster.n8n[0].secret_manager_config[0].enabled == false
    )
    error_message = "secret_manager_config must render enabled = false on the default plan."
  }

  assert {
    condition     = output.gke_kms_key_id == null
    error_message = "gke_kms_key_id must be null when the module configures no GKE key."
  }

  assert {
    condition = (
      length(google_kms_crypto_key.gke) == 0 &&
      length(google_kms_crypto_key_iam_member.gke) == 0 &&
      length(google_project_service_identity.gke) == 0
    )
    error_message = "No GKE CMEK key, IAM grant, or service identity must be created by default."
  }
}

run "module_created_gke_key_wires_key_ring_and_iam" {
  command = plan

  variables {
    create_kms_key_ring = true
    create_gke_kms_key  = true
  }

  assert {
    condition     = length(google_kms_key_ring.n8n) == 1
    error_message = "create_kms_key_ring = true must create the shared key ring."
  }

  assert {
    condition     = length(google_kms_crypto_key.gke) == 1
    error_message = "create_gke_kms_key = true must create the GKE CryptoKey."
  }

  assert {
    condition = (
      length(google_kms_crypto_key_iam_member.gke) == 1 &&
      google_kms_crypto_key_iam_member.gke[0].role == "roles/cloudkms.cryptoKeyEncrypterDecrypter" &&
      google_kms_crypto_key_iam_member.gke[0].member == "serviceAccount:service-${data.google_project.n8n.number}@container-engine-robot.iam.gserviceaccount.com"
    )
    error_message = "A module-created key must grant roles/cloudkms.cryptoKeyEncrypterDecrypter to this project's container-engine-robot service agent, not some other role or principal."
  }

  assert {
    condition = (
      length(google_project_service_identity.gke) == 1 &&
      google_project_service_identity.gke[0].project == "test-project" &&
      google_project_service_identity.gke[0].service == "container.googleapis.com"
    )
    error_message = "A module-created GKE key must materialize the target project's GKE service agent before granting IAM."
  }

  # database_encryption's key_name feeds from the module-created key's
  # computed id, which stays unknown under the mock provider at plan time
  # (see AGENTS.md, "Known mock provider limitations"); the rendered
  # database_encryption block itself is exercised with a known literal key
  # in existing_gke_key_creates_no_key_or_iam below instead.

  # CKV_GCP_43: every module-created CMEK key rotates within 90 days.
  assert {
    condition     = google_kms_crypto_key.gke[0].rotation_period == "7776000s"
    error_message = "A module-created GKE CryptoKey must rotate every 90 days."
  }

  assert {
    condition = (
      try(google_kms_crypto_key.gke[0].labels["managed_by"], null) == "terraform" &&
      try(google_kms_crypto_key.gke[0].labels["app"], null) == "n8n"
    )
    error_message = "A module-created GKE CryptoKey must carry the module's standard labels (local.gcp_labels)."
  }
}

run "existing_gke_key_creates_no_key_or_iam" {
  command = plan

  variables {
    existing_gke_kms_key_id = "projects/test-project/locations/us-east4/keyRings/shared/cryptoKeys/gke"
  }

  assert {
    condition     = length(google_kms_key_ring.n8n) == 0
    error_message = "An existing key must not require a module-managed key ring."
  }

  assert {
    condition     = length(google_kms_crypto_key.gke) == 0
    error_message = "An existing key must not be created."
  }

  assert {
    condition     = length(google_kms_crypto_key_iam_member.gke) == 0
    error_message = "An existing key must get no module-managed IAM grant."
  }

  assert {
    condition = (
      google_container_cluster.n8n[0].database_encryption[0].state == "ENCRYPTED" &&
      google_container_cluster.n8n[0].database_encryption[0].key_name == "projects/test-project/locations/us-east4/keyRings/shared/cryptoKeys/gke"
    )
    error_message = "The managed cluster must use the supplied existing key."
  }

  assert {
    condition     = output.gke_kms_key_id == "projects/test-project/locations/us-east4/keyRings/shared/cryptoKeys/gke"
    error_message = "gke_kms_key_id must report the supplied existing key."
  }
}

run "existing_gke_kms_key_id_malformed_shape_fails" {
  command = plan

  variables {
    existing_gke_kms_key_id = "not-a-fully-qualified-key-id"
  }

  expect_failures = [var.existing_gke_kms_key_id]
}

run "existing_gke_kms_key_id_region_mismatch_fails" {
  command = plan

  variables {
    # gcp_region is "us-east4" (file-level variables block above); this key's
    # location segment deliberately does not match it.
    existing_gke_kms_key_id = "projects/test-project/locations/europe-west1/keyRings/shared/cryptoKeys/gke"
  }

  expect_failures = [var.existing_gke_kms_key_id]
}

run "create_and_existing_gke_key_are_mutually_exclusive" {
  command = plan

  variables {
    create_gke_kms_key      = true
    existing_gke_kms_key_id = "projects/test-project/locations/us-east4/keyRings/shared/cryptoKeys/gke"
  }

  expect_failures = [var.create_gke_kms_key]
}

run "module_created_gke_key_without_ring_reference_fails" {
  command = plan

  variables {
    create_gke_kms_key = true
    # create_kms_key_ring left false and existing_kms_key_ring_id unset.
  }

  expect_failures = [var.existing_kms_key_ring_id]
}

# The shared ring's location validations gained a GKE branch: a GKE key must
# share gcp_region with the cluster, whether the ring is referenced or
# module-created, and a ring cannot serve GKE and a GCS location that differs
# from gcp_region at the same time.

run "existing_ring_in_wrong_region_for_gke_key_fails" {
  command = plan

  variables {
    create_gke_kms_key       = true
    existing_kms_key_ring_id = "projects/test-project/locations/europe-west1/keyRings/shared"
  }

  expect_failures = [var.existing_kms_key_ring_id]
}

run "managed_ring_location_override_mismatch_for_gke_key_fails" {
  command = plan

  variables {
    create_kms_key_ring   = true
    create_gke_kms_key    = true
    kms_key_ring_location = "europe-west1"
  }

  expect_failures = [var.kms_key_ring_location]
}

run "managed_ring_shared_by_gke_and_gcs_in_other_location_fails" {
  command = plan

  variables {
    create_kms_key_ring = true
    create_gke_kms_key  = true
    create_gcs_kms_key  = true
    gcs_location        = "EU"
  }

  expect_failures = [var.kms_key_ring_location]
}

run "gke_kms_ignored_when_existing_cluster_triggers_warning" {
  command = plan

  variables {
    create_gke                             = false
    existing_gke_cluster_name              = "shared-cluster"
    existing_gke_prerequisites_attestation = true
    create_gke_kms_key                     = true
    create_kms_key_ring                    = true
  }

  expect_failures = [check.gke_kms_ignored_when_existing]

  assert {
    condition = (
      length(google_kms_key_ring.n8n) == 0 &&
      length(google_kms_crypto_key.gke) == 0 &&
      length(google_kms_crypto_key_iam_member.gke) == 0
    )
    error_message = "Ignored GKE CMEK inputs must not create a key ring, key, or IAM binding for an existing cluster."
  }

  assert {
    condition     = output.gke_kms_key_id == null
    error_message = "gke_kms_key_id must be null when create_gke = false."
  }
}

# ── Secret Manager CSI driver add-on ───────────────────────────────────────────

run "gke_secret_manager_addon_renders_when_enabled" {
  command = plan

  variables {
    gke_secret_manager_addon_enabled = true
  }

  assert {
    condition = (
      length(google_container_cluster.n8n[0].secret_manager_config) == 1 &&
      google_container_cluster.n8n[0].secret_manager_config[0].enabled == true
    )
    error_message = "secret_manager_config must render enabled = true when gke_secret_manager_addon_enabled is true."
  }
}

run "gke_secret_manager_addon_ignored_when_existing_cluster_triggers_warning" {
  command = plan

  variables {
    create_gke                             = false
    existing_gke_cluster_name              = "shared-cluster"
    existing_gke_prerequisites_attestation = true
    gke_secret_manager_addon_enabled       = true
  }

  expect_failures = [check.gke_tuning_ignored_when_existing]
}

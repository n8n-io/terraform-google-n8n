# ── GKE cluster + node pool ───────────────────────────────────────────────────
# Regional, VPC-native cluster with Workload Identity enabled. Node-pool
# autoscaling is native to GKE. The cluster is created without a default node
# pool at all (initial_node_count and node_config omitted below) and a
# managed pool is attached so its shape is fully declared here.
#
# create_gke gates the cluster, node pool, node service account, and node IAM
# as a single unit (D3): with create_gke = false the caller supplies an
# existing regional cluster instead (see the data lookup and prerequisites
# checks below, and locals.tf's effective_gke_* locals).

# Curated Checkov exceptions for this cluster:
#
# CKV_GCP_65 (RBAC via Google Groups): authenticator_groups_config is opt-in
# via var.gke_security_group. Default null omits the block entirely,
# matching current behavior, so the checkov:skip below stays in place for
# that default case: Google requires a group named exactly
# gke-security-groups@<domain> in the caller's own Google Workspace or Cloud
# Identity directory, with the caller's access groups nested in it, before
# the group can be set here; this module cannot create or populate one on a
# generic project.
#
# CKV_GCP_66 (Binary Authorization): requires a project-level admission
# policy and, to provide real protection, an attestor pipeline that is a
# separate platform decision outside this module's ownership contract (D3's
# GKE scope). Enabling it against an unconfigured project's default
# permissive policy would add an API dependency and a cluster field with no
# actual admission protection; document and let interested operators layer it
# on deliberately once they have a policy to enforce.

# Known, unsuppressed Checkov regression from omitting node_config below
# (n8n-io/terraform-google-n8n#55): CKV_GCP_69 ("Ensure the GKE Metadata
# Server is Enabled") supports both google_container_cluster and
# google_container_node_pool, but unlike its CKV_GCP_68/CKV_GCP_72 siblings
# (which return UNKNOWN, not FAILED, when a cluster resource has no
# node_config at all, deferring to the node pool), its own check always
# returns FAILED when node_config is absent
# (checkov/terraform/checks/resource/gcp/GKEMetadataServerIsEnabled.py).
# google_container_node_pool.n8n below still sets workload_metadata_config,
# unchanged; the finding is purely about the cluster resource no longer
# carrying a redundant copy of it, which the provider's own
# remove_default_node_pool deprecation guidance (schema Deprecated string on
# that field) asks modules to drop. No `checkov:skip` is added here per this
# change's explicit instructions; `tests/scripts/check-checkov.sh` fails on
# this one check until a maintainer decides whether to accept it as a
# checkov false positive (and adjust the CI gate/baseline accordingly) or
# file it upstream.
resource "google_container_cluster" "n8n" {
  count = var.create_gke ? 1 : 0

  # checkov:skip=CKV_GCP_65: intentional, requires caller-owned Google Group, see resource comment above.
  # checkov:skip=CKV_GCP_66: intentional, out of module scope, see resource comment above.
  # checkov:skip=CKV_GCP_21: false positive, resource_labels is set below from local.gcp_labels; Checkov cannot resolve that merge() once it contains the conditional google_partner_attribution_label map and reports the cluster as unlabeled.

  name     = local.name_prefix
  project  = var.project_id
  location = var.gcp_region

  network    = local.effective_network_self_link
  subnetwork = local.effective_subnetwork_self_link

  # initial_node_count and node_config are both omitted (rather than the
  # deprecated remove_default_node_pool = true + initial_node_count = 1) so
  # GKE creates the cluster without a default node pool in the first place.
  # The provider deprecated remove_default_node_pool from 8.9.0 in favor of
  # this; the replacement needs a control-plane version of
  # 1.36.4-gke.1469000 or later. See the precondition at the bottom of this
  # resource for the one default combination (gke_release_channel = STABLE
  # with gke_min_master_version unset) known to land below that floor today,
  # and docs/build-time-decisions.md for the full writeup.

  deletion_protection = var.gke_deletion_protection

  release_channel {
    channel = var.gke_release_channel
  }
  min_master_version = var.gke_min_master_version != "" ? var.gke_min_master_version : null

  # Both maintenance inputs default to a shape (null / []) that renders no
  # maintenance_policy block at all, so the plan is unchanged for callers who
  # don't set either; see gke_maintenance_recurring_window's and
  # gke_maintenance_exclusions's descriptions in variables_gcp.tf.
  dynamic "maintenance_policy" {
    for_each = var.gke_maintenance_recurring_window != null || length(var.gke_maintenance_exclusions) > 0 ? [1] : []

    content {
      dynamic "recurring_window" {
        for_each = var.gke_maintenance_recurring_window != null ? [var.gke_maintenance_recurring_window] : []

        content {
          start_time = recurring_window.value.start_time
          end_time   = recurring_window.value.end_time
          recurrence = recurring_window.value.recurrence
        }
      }

      dynamic "maintenance_exclusion" {
        for_each = var.gke_maintenance_exclusions

        content {
          exclusion_name = maintenance_exclusion.value.name
          start_time     = maintenance_exclusion.value.start_time
          end_time       = maintenance_exclusion.value.end_time

          exclusion_options {
            scope = maintenance_exclusion.value.scope
          }
        }
      }
    }
  }

  # VPC-native (alias IPs) using the subnet's secondary ranges.
  networking_mode = "VPC_NATIVE"
  ip_allocation_policy {
    cluster_secondary_range_name  = local.effective_pods_range_name
    services_secondary_range_name = local.effective_services_range_name
  }

  # Workload Identity: bind KSAs to Google service accounts.
  workload_identity_config {
    workload_pool = "${var.project_id}.svc.id.goog"
  }

  # CKV_GCP_13: client-certificate authentication is not requested (GKE has
  # not issued client certificates by default for years); this makes that
  # explicit in configuration rather than relying on an unstated API default.
  master_auth {
    client_certificate_config {
      issue_client_certificate = false
    }
  }

  # CKV_GCP_61: intranode visibility, so pod-to-pod traffic on the same node is
  # also visible to the subnet's VPC Flow Logs (network.tf).
  enable_intranode_visibility = true

  # CKV_GCP_12: Dataplane V2 (Cilium-based), GKE's own recommended default,
  # which enforces Kubernetes NetworkPolicy natively. The legacy Calico-based
  # network_policy add-on is explicitly left disabled, as Google recommends
  # when datapath_provider is ADVANCED_DATAPATH: enabling both is redundant
  # and unsupported together. This is an intentional breaking default:
  # upgrading a LEGACY_DATAPATH cluster forces replacement (datapath_provider
  # is ForceNew in the Google provider, in 6.x and 8.x alike).
  # See docs/upgrading-n8n.md before applying to an existing deployment.
  datapath_provider = "ADVANCED_DATAPATH"
  network_policy {
    enabled = false
  }

  # gke_enable_private_endpoint (default false, preserving the current
  # publicly reachable control plane) disables client access through the
  # public endpoint; only
  # in-VPC, peered, or VPN/Interconnect-connected traffic can then reach it.
  # Google requires every master_authorized_networks_config entry to be a
  # reserved (RFC 1918) network once the public endpoint is gone (a public
  # CIDR is rejected outright) - enforced by gke_enable_private_endpoint's
  # own validation in variables_gcp.tf, which also requires
  # gke_control_plane_authorized_networks to be non-empty in that mode.
  # enable_private_endpoint is not ForceNew in the provider, so flipping it
  # updates the cluster in place.
  # master_global_access_config is left at the provider default (disabled):
  # the private endpoint only resolves from the same region as the cluster;
  # an apply host outside gcp_region needs a region-matched peered network,
  # or a fork of this resource to add that block.
  private_cluster_config {
    enable_private_nodes    = var.gke_enable_private_nodes
    enable_private_endpoint = var.gke_enable_private_endpoint
    master_ipv4_cidr_block  = var.gke_enable_private_nodes ? var.gke_control_plane_cidr : null
  }

  dynamic "master_authorized_networks_config" {
    for_each = length(var.gke_control_plane_authorized_networks) > 0 ? [1] : []
    content {
      dynamic "cidr_blocks" {
        for_each = var.gke_control_plane_authorized_networks
        content {
          cidr_block   = cidr_blocks.value.cidr_block
          display_name = cidr_blocks.value.display_name
        }
      }
    }
  }

  # Application-layer Secrets Encryption (etcd). Opt-in: omitted entirely
  # (rather than rendered with state = "DECRYPTED") unless
  # local.effective_gke_kms_key_id is set, so the default plan carries no
  # database_encryption block at all (kms.tf: create_gke_kms_key /
  # existing_gke_kms_key_id). The provider marks database_encryption
  # Optional+Computed, so omitting the block means "do not manage", not
  # "decrypt": a cluster that was ever encrypted stays encrypted after both
  # inputs are cleared. Rendering DECRYPTED here instead would silently
  # decrypt a cluster encrypted out of band; see docs/destroy-cleanup.md for
  # the deliberate way to turn encryption off.
  dynamic "database_encryption" {
    for_each = local.effective_gke_kms_key_id != null ? [1] : []
    content {
      state    = "ENCRYPTED"
      key_name = local.effective_gke_kms_key_id
    }
  }

  # Secret Manager CSI driver add-on. Opt-in (D7): lets pods mount Secret
  # Manager secrets as files; see variables_gcp.tf's
  # gke_secret_manager_addon_enabled for the full wiring note. Always
  # rendered, never a dynamic block: removing the block does not send
  # enabled = false to GKE (the provider sends no add-on config at all), so
  # setting the input back to false would leave the add-on running. The
  # provider stores [{enabled = false}] for a cluster without the add-on, so
  # an explicit enabled = false causes no plan diff.
  secret_manager_config {
    enabled = var.gke_secret_manager_addon_enabled
  }

  # RBAC via Google Groups (opt-in, CKV_GCP_65 above): omitted (empty
  # dynamic-block iterable) unless var.gke_security_group is set, matching
  # current behavior. The provider marks authenticator_groups_config
  # Optional+Computed, so omitting the block means "do not manage", not
  # "disable": a cluster that ever had a group keeps it after the input is
  # cleared, and Terraform shows no diff. The provider only sends
  # enabled = false for an explicit empty security_group, which this module
  # does not expose (the disable path is unverified against a live
  # cluster), so the module treats enabling it as one-way (same contract as
  # database_encryption above).
  dynamic "authenticator_groups_config" {
    for_each = var.gke_security_group != null ? [var.gke_security_group] : []
    content {
      security_group = authenticator_groups_config.value
    }
  }

  resource_labels = local.gcp_labels

  # Precondition instead of a check at the top of this file: GKE's STABLE
  # channel currently defaults new clusters to a control-plane version older
  # than 1.36.4-gke.1469000, the floor this cluster's no-default-node-pool
  # create path (initial_node_count/node_config both omitted above) needs.
  # RAPID, REGULAR, and EXTENDED currently default above that floor; an
  # explicit gke_min_master_version is the caller's own informed choice
  # (docs/versioning.md already asks callers to confirm their channel still
  # offers a pinned minor), so only the STABLE-with-no-override combination
  # is checked here. See docs/build-time-decisions.md.
  lifecycle {
    precondition {
      condition     = !(var.gke_release_channel == "STABLE" && var.gke_min_master_version == "")
      error_message = "gke_release_channel = \"STABLE\" with gke_min_master_version left empty lets GKE pick the STABLE channel's own default control-plane version for a new cluster. That default is currently older than 1.36.4-gke.1469000, the floor the provider needs to create a cluster without a default node pool. Set gke_min_master_version to an explicit 1.36.4-gke.1469000-or-later version, or switch gke_release_channel to REGULAR or RAPID. See https://docs.cloud.google.com/kubernetes-engine/docs/release-notes for current channel defaults, and docs/build-time-decisions.md."
    }
  }

  # PSA peering must exist before the cluster if Cloud SQL/Memorystore are
  # used. Also wait for the module-created key's IAM grant (kms.tf): GKE
  # checks roles/cloudkms.cryptoKeyEncrypterDecrypter on the key during
  # cluster creation, so the grant must land before the cluster, not race it.
  depends_on = [
    google_service_networking_connection.psa,
    google_kms_crypto_key_iam_member.gke,
  ]
}

# ── Node service account (least privilege) ────────────────────────────────────
# Without an explicit service_account, GKE nodes run as the project's default
# Compute Engine SA, which often carries broad roles (Editor). Nodes keep the
# cloud-platform OAuth scope (Google's current guidance); the IAM roles on this
# dedicated SA are what actually bound node-level access. Pod-level access to
# Google APIs goes through Workload Identity (workload_identity.tf), not this SA.

locals {
  # Minimal role set Google recommends for GKE node service accounts:
  # logging/monitoring pipelines plus image pulls from Artifact Registry.
  node_sa_roles = [
    "roles/logging.logWriter",
    "roles/monitoring.metricWriter",
    "roles/monitoring.viewer",
    "roles/stackdriver.resourceMetadata.writer",
    "roles/artifactregistry.reader",
  ]
}

resource "google_service_account" "nodes" {
  count = var.create_gke ? 1 : 0

  account_id   = substr("${local.name_prefix}-nodes", 0, 30)
  project      = var.project_id
  display_name = "GKE node pool (${local.name_prefix})"
}

resource "google_project_iam_member" "nodes" {
  for_each = var.create_gke ? toset(local.node_sa_roles) : toset([])

  project = var.project_id
  role    = each.value
  member  = "serviceAccount:${google_service_account.nodes[0].email}"
}

resource "google_container_node_pool" "n8n" {
  count = var.create_gke ? 1 : 0

  name     = "${local.name_prefix}-pool"
  project  = var.project_id
  location = var.gcp_region
  cluster  = google_container_cluster.n8n[0].name

  autoscaling {
    min_node_count = var.gke_node_min_per_zone
    max_node_count = var.gke_node_max_per_zone
  }

  management {
    auto_repair  = true
    auto_upgrade = true
  }

  node_config {
    machine_type = var.gke_node_type
    disk_size_gb = var.gke_node_disk_size_gb
    disk_type    = var.gke_node_disk_type

    # Dedicated least-privilege SA; see the node service account section above.
    service_account = google_service_account.nodes[0].email

    # Cloud API access; fine-grained authz is via Workload Identity per pod.
    oauth_scopes = ["https://www.googleapis.com/auth/cloud-platform"]

    # Required so pods can use Workload Identity.
    workload_metadata_config {
      mode = "GKE_METADATA"
    }

    # CKV_GCP_68/CKV_GCP_72: Secure Boot and Integrity Monitoring for these
    # Shielded VM nodes. Both are already GKE's own default; this only makes
    # that explicit rather than relying on an unstated API default.
    shielded_instance_config {
      enable_secure_boot          = true
      enable_integrity_monitoring = true
    }

    labels = local.gcp_labels

    # GCE labels on the node VMs themselves. node_config.labels above are
    # Kubernetes node labels and do not reach the VMs. GKE also propagates the
    # cluster's resource_labels to node VMs and attached disks, but only through
    # an hourly background process, so the partner consumption tracking label
    # is set here as well: node pool labels apply when the nodes are created and
    # override cluster labels on conflict. Only that label, not all of
    # gcp_labels, so an unset google_partner_attribution_label leaves
    # resource_labels empty (labels above still carries gcp_labels). Changing
    # either map updates the node pool in place, and GKE applies that by
    # recreating the nodes.
    resource_labels = local.google_partner_attribution_labels
  }

  # Nodes must come up with their logging/monitoring roles already granted, or
  # early node logs are dropped; node_config.service_account only implies a
  # dependency on the SA itself, not on the role bindings.
  depends_on = [google_project_iam_member.nodes]
}

# ── Existing GKE cluster (customer-managed) ───────────────────────────────────
# create_gke = false reads the named regional cluster instead of creating one.
# The module trusts existing_gke_prerequisites_attestation (validated in
# variables_gcp.tf) for properties it cannot safely audit (permissions,
# reachability, capacity, native controllers), and checks only the facts this
# data source can observe: VPC-native networking and Workload Identity.
data "google_container_cluster" "existing" {
  count = var.create_gke ? 0 : 1

  name     = var.existing_gke_cluster_name
  project  = var.project_id
  location = var.gcp_region

  lifecycle {
    postcondition {
      condition     = self.networking_mode == "VPC_NATIVE"
      error_message = "Existing GKE cluster '${var.existing_gke_cluster_name}' must use VPC-native (alias IP) networking; ${self.networking_mode} clusters are not supported."
    }

    postcondition {
      condition     = try(self.workload_identity_config[0].workload_pool, "") != ""
      error_message = "Existing GKE cluster '${var.existing_gke_cluster_name}' must have Workload Identity enabled."
    }

    postcondition {
      condition = (
        var.existing_gke_workload_identity_pool != null ||
        try(self.workload_identity_config[0].workload_pool, "") == "${var.project_id}.svc.id.goog"
      )
      error_message = "Existing GKE cluster '${var.existing_gke_cluster_name}' has a Workload Identity pool that does not belong to project_id (${var.project_id}). Set existing_gke_workload_identity_pool explicitly to confirm this cross-project binding is intended."
    }
  }
}

# ── Terraform & provider requirements ──────────────────────────────────────
# Declares the minimum Terraform CLI and the providers this module needs.
# Provider configuration (region, auth, kube/helm wiring) is the caller's job
# (see examples/small/providers.tf).

terraform {
  # >= 1.9 was sufficient for stable cross-variable references in validation
  # blocks (the module also uses dynamic blocks and optional() object
  # attributes). Two things raise the floor to >= 1.13:
  #   - The postgres_password_write_only opt-in (cloudsql.tf): an
  #     `ephemeral = true` variable (postgres_password_wo) needs Terraform
  #     1.10's ephemeral-value support, and feeding it into
  #     google_sql_user.n8n's password_wo argument needs 1.11's
  #     write-only-argument support for managed resources. Both are parsed
  #     unconditionally from this module's HCL regardless of whether any
  #     caller sets postgres_password_write_only, so the floor is module-wide.
  #   - `terraform test` on 1.12 and older leaves roughly one provider
  #     process running per run block until the command exits, so a large
  #     test file can exhaust CI memory (n8n-io/terraform-google-n8n#30).
  #     1.13.0 does not leak them. CI runs every test suite on 1.13.0 as well
  #     as on its current TF_VERSION, so this floor stays tested.
  required_version = ">= 1.13"

  required_providers {
    # GCP substrate: GKE, Cloud SQL, Memorystore, GCS, networking, IAM, DNS.
    # ~> 8.9 (was ~> 8.0): gke.tf creates the GKE cluster without a default
    # node pool (initial_node_count and node_config both omitted) instead of
    # the deprecated remove_default_node_pool, which needs two things 8.9.0
    # adds: the no-default-pool create path itself, and a diff-suppression
    # function that lets an existing cluster's initial_node_count be removed
    # from config without a ForceNew diff (n8n-io/terraform-google-n8n#55).
    # The module was otherwise checked against google provider v8.7.0
    # (docs/build-time-decisions.md re-checks every ForceNew/in-place claim
    # against it); other 8.x releases from 8.9.0 on are not separately
    # verified. 8.x keeps the 6.23 features this module needs
    # (google_sql_user's password_wo / password_wo_version for
    # postgres_password_write_only, cloudsql.tf, and
    # google_container_cluster.secret_manager_config in gke.tf), and adds
    # google_service_networking_connection's "REMOVE_PEERING" deletion_policy
    # (8.1), which network.tf does not use yet.
    google = {
      source  = "hashicorp/google"
      version = "~> 8.9"
    }
    # Materializes Google-managed service agents before CMEK IAM grants.
    # Kept in lockstep with google (docs/versioning.md). The module uses no
    # google-beta-only write-only argument; the floor moves with google only.
    google-beta = {
      source  = "hashicorp/google-beta"
      version = "~> 8.9"
    }
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = "~> 3.0"
    }
    helm = {
      source  = "hashicorp/helm"
      version = "~> 3.0"
    }
    # Apply the GKE Ingress CRs (BackendConfig/FrontendConfig/ManagedCertificate).
    kubectl = {
      source  = "gavinbunney/kubectl"
      version = "~> 1.14"
    }
    # Self-signed cert for tls_mode = self_signed.
    tls = {
      source  = "hashicorp/tls"
      version = "~> 4.0"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.0"
    }
    time = {
      source  = "hashicorp/time"
      version = "~> 0.14"
    }
  }
}

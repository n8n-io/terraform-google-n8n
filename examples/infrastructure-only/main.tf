# ── Example: infrastructure-only (create_kubernetes_resources = false) ───────
# Small-tier sizing, as examples/small, but Terraform provisions Google Cloud
# only and makes no call to the Kubernetes API. This root configures no
# kubernetes, helm or kubectl provider. You install KEDA and n8n yourself with
# your own tooling (Helm, Argo CD, Flux) from the module's outputs; the README
# walks through it with kubectl and helm.
#
# What stays module-managed: VPC, GKE cluster and node pool, Cloud SQL,
# Memorystore (AUTH and TLS off by default), GCS and its HMAC key, KMS, the
# Workload Identity binding, the global static IP, the Cloud DNS A-record when
# cloud_dns_zone_name is set, and, for tls_mode = custom or self_signed, the
# pre-shared certificate the Ingress will reference. What becomes yours: KEDA, the namespace, every
# Secret, the n8n Helm release, the BackendConfig/FrontendConfig/
# ManagedCertificate/TriggerAuthentication objects, the webhook HPA and
# PodDisruptionBudgets, and the Ingress.
#
# Intended for new deployments: flipping create_kubernetes_resources to false
# on a running deployment makes Terraform uninstall n8n and delete the
# namespace and the Secrets it created.

module "n8n" {
  source = "../.."

  project_id           = var.project_id
  gcp_region           = var.gcp_region
  friendly_name_prefix = var.friendly_name_prefix
  n8n_fqdn             = var.n8n_fqdn

  create_kubernetes_resources = false

  # A literal license key is rejected in this mode: the license reaches n8n
  # through a Secret you create (README step 3). Null (the default) means the
  # module's fixed n8n-license-secret / license-key.
  n8n_license_key_secret_ref = var.n8n_license_key_secret_ref
  n8n_image_tag              = var.n8n_image_tag
  gcs_location               = var.gcs_location

  # Set true only if your creds have org-policy admin (see variable docs).
  manage_sa_key_org_policy = var.manage_sa_key_org_policy

  n8n_main_hpa_min_replicas = var.n8n_main_hpa_min_replicas

  # Teardown controls (safe defaults; flip to allow `terraform destroy`).
  gke_deletion_protection      = var.gke_deletion_protection
  postgres_deletion_protection = var.postgres_deletion_protection
  gcs_force_destroy            = var.gcs_force_destroy

  # Backup tuning passthrough (both default null: provider's own default).
  postgres_backup_retained_backups        = var.postgres_backup_retained_backups
  postgres_transaction_log_retention_days = var.postgres_transaction_log_retention_days

  # Additional hostnames (default []: none).
  n8n_additional_domains = var.n8n_additional_domains

  # TLS-inspecting / TLS-terminating proxy passthrough (all default to "none").
  n8n_extra_ca_pem = var.n8n_extra_ca_pem
  n8n_proxy_hops   = var.n8n_proxy_hops
  n8n_extra_env    = var.n8n_extra_env

  # DNS + TLS: manage the record in Cloud DNS, Google-managed cert. The
  # ManagedCertificate object itself is yours (n8n_managed_certificate_manifest).
  cloud_dns_zone_name = var.cloud_dns_zone_name
  tls_mode            = "google_managed"
}

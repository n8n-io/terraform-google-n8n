# ── App DNS ───────────────────────────────────────────────────────────────────

output "static_ip" {
  description = "Reserved global static IP of the module-managed L7 load balancer. Point n8n_fqdn (an A record) at this. The base module creates the record when cloud_dns_zone_name is set; otherwise create it in your DNS provider (as examples/cloudflare does). Null when create_ingress = false; the caller owns the load balancer and its address."
  value       = var.create_ingress ? google_compute_global_address.lb[0].address : null
}

output "n8n_url" {
  description = "URL to access n8n once DNS propagates and the cert is active"
  value       = "https://${local.n8n_fqdn}"
}

output "lb_ingress_ip" {
  description = "IP the module-managed Ingress reports once the LB is provisioned (should match static_ip). Null when create_ingress = false or create_kubernetes_resources = false; in either case the caller's own ingress reports its own address."
  value = var.create_ingress && var.create_kubernetes_resources ? try(
    kubernetes_ingress_v1.n8n[0].status[0].load_balancer[0].ingress[0].ip,
    "LB not yet provisioned, run: kubectl get ingress n8n-ingress -n ${var.n8n_kube_namespace}"
  ) : null
}

# ── Secrets (retrieve with terraform output -raw <name>) ──────────────────────

output "n8n_encryption_key" {
  description = "n8n encryption key: the direct n8n_encryption_key when supplied, else the generated key. Back this up; losing it makes all stored credentials unreadable. Null when existing_n8n_core_secret_name supplies an existing core Secret, or when create_kubernetes_resources = false (the operator then owns the core Secret and the key in it); the module generates and reads no encryption key on those paths."
  value       = local.effective_encryption_key
  sensitive   = true
}

output "n8n_database_password" {
  description = "Database password. Module-managed when create_postgres_instance = true, else the effective direct/Secret-reference value (null when supplied only via n8n_database_password_secret_ref, which the module never reads; also null when postgres_password_write_only = true, because the password never leaves the write-only password_wo argument for Terraform to expose)."
  value       = var.create_postgres_instance ? (var.postgres_password_write_only ? null : random_password.db_password[0].result) : var.n8n_database_password
  sensitive   = true
}

output "gcs_hmac_access_id" {
  description = "GCS HMAC access key ID for the n8n S3-compatible binary storage driver (module-created or caller-supplied in BYO mode)."
  value       = local.hmac_access_id
  sensitive   = true
}

output "gcs_hmac_secret" {
  description = "GCS HMAC secret for the n8n S3-compatible binary storage driver. Null in BYO mode when supplied via an existing Secret (gcs_hmac_secret_name)."
  value       = local.s3_secret_value
  sensitive   = true
}

# ── Infrastructure (ownership-neutral effective coordinates) ──────────────────
# Managed and customer-managed configurations return the same output names.
# Values are null when the underlying attribute does not exist on the
# selected path (e.g. no Cloud SQL connection_name for external PostgreSQL).

output "postgres_host" {
  description = "Effective PostgreSQL host: the module-managed Cloud SQL private IP, or the supplied external n8n_database_host."
  value       = local.effective_postgres_host
}

output "postgres_private_ip" {
  description = "Cloud SQL private IP (VPC-internal). Null when create_postgres_instance = false; use postgres_host or n8n_database_host instead."
  value       = var.create_postgres_instance ? google_sql_database_instance.n8n[0].private_ip_address : null
}

output "postgres_connection_name" {
  description = "Cloud SQL instance connection name (project:region:instance). Null when create_postgres_instance = false."
  value       = var.create_postgres_instance ? google_sql_database_instance.n8n[0].connection_name : null
}

output "postgres_kms_key_id" {
  description = "Effective Cloud KMS key ID protecting the module-managed Cloud SQL instance: the module-created key, the supplied existing_postgres_kms_key_id, or null for Google-managed encryption. Always null when create_postgres_instance = false."
  value       = var.create_postgres_instance ? local.effective_postgres_kms_key_id : null
}

output "redis_host" {
  description = "Effective Redis host: the module-managed Memorystore host, or the supplied external redis_host."
  value       = local.effective_redis_host
}

output "redis_port" {
  description = "Effective Redis port: 6379 for module-managed Memorystore, or the supplied external redis_port."
  value       = local.effective_redis_port
}

output "redis_tls_enabled" {
  description = "Whether the effective Redis connection uses TLS: redis_transit_encryption_enabled for module-managed Memorystore, or the supplied external redis_tls_enabled."
  value       = local.effective_redis_tls_enabled
}

output "redis_username" {
  description = "Effective external Redis ACL username (redis_username). Always null for module-managed Memorystore, which has no concept of one."
  value       = local.effective_redis_username
}

output "redis_kms_key_id" {
  description = "Effective Cloud KMS key ID protecting the module-managed Memorystore instance: the module-created key, the supplied existing_redis_kms_key_id, or null for Google-managed encryption. Always null when create_redis_instance = false."
  value       = var.create_redis_instance ? local.effective_redis_kms_key_id : null
}

output "redis_exporter_service_name" {
  description = "Kubernetes Service name exposing the opt-in Redis exporter's metrics port (9121), for a caller-managed ServiceMonitor or scrape config. Null when redis_exporter_enabled = false or create_kubernetes_resources = false."
  value       = var.redis_exporter_enabled && var.create_kubernetes_resources ? kubernetes_service_v1.redis_exporter[0].metadata[0].name : null
}

output "gcs_bucket_name" {
  description = "Effective GCS bucket used for n8n binary storage: module-created or the supplied existing_gcs_bucket_name."
  value       = local.effective_gcs_bucket_name
}

output "gcs_kms_key_id" {
  description = "Effective Cloud KMS key ID protecting the module-managed GCS bucket: the module-created key, the supplied existing_gcs_kms_key_id, or null for Google-managed encryption. Always null when create_gcs_bucket = false."
  value       = var.create_gcs_bucket ? local.effective_gcs_kms_key_id : null
}

output "gke_kms_key_id" {
  description = "Cloud KMS key ID the module configures for the module-managed GKE cluster's application-layer secrets encryption: the module-created key, or the supplied existing_gke_kms_key_id. Null when the module configures no key, which does not prove the cluster is unencrypted: a cluster encrypted before both inputs were cleared, or out of band, stays encrypted. Always null when create_gke = false."
  value       = var.create_gke ? local.effective_gke_kms_key_id : null
}

output "workload_identity_service_account" {
  description = "Google service account the n8n pods impersonate via Workload Identity."
  value       = google_service_account.n8n.email
}

output "workload_identity_pool" {
  description = "Effective Workload Identity pool the n8n Google service account is bound into (<project_id>.svc.id.goog, or existing_gke_workload_identity_pool for a cross-project existing cluster)."
  value       = local.effective_gke_workload_identity_pool
}

output "network_id" {
  description = "Effective network ID: the module-created VPC, or the supplied existing_network_name."
  value       = local.effective_network_id
}

output "subnetwork_self_link" {
  description = "Effective subnetwork self-link: the module-created subnet, or the supplied existing_subnetwork_name."
  value       = local.effective_subnetwork_self_link
}

# ── Cluster (wire the kubernetes/helm/kubectl providers in your root/example) ──

output "gke_cluster_name" {
  description = "Effective GKE cluster name: module-managed, or the supplied existing_gke_cluster_name."
  value       = local.effective_gke_cluster_name
}

output "gke_cluster_endpoint" {
  description = "Effective GKE control-plane endpoint. Pass to the kubernetes/helm providers as host (https://<endpoint>). Resolves to the module-managed cluster's endpoint, or to the existing cluster named by existing_gke_cluster_name. When create_gke is true and var.gke_enable_private_endpoint is true, this is the private endpoint IP; only a host with network connectivity to it (in-VPC, peered, or VPN/Interconnect-connected, within the same region as gcp_region unless master_global_access_config is enabled out of band) can actually reach it, so the kubernetes/helm/kubectl providers and any CI/CD runner applying this module need that connectivity."
  value       = local.effective_gke_cluster_endpoint
}

output "gke_cluster_ca_certificate" {
  description = "Effective base64-encoded GKE cluster CA. Pass to kubernetes/helm providers as cluster_ca_certificate (after base64decode). Resolves to the module-managed cluster's CA, or to the existing cluster named by existing_gke_cluster_name."
  value       = local.effective_gke_cluster_ca_certificate
  sensitive   = true
}

output "kubectl_config_command" {
  description = "Command to configure kubectl for this cluster. Adds --internal-ip when the module-managed cluster has gke_enable_private_endpoint = true, so kubectl uses the private endpoint."
  value       = "gcloud container clusters get-credentials ${local.effective_gke_cluster_name} --region ${var.gcp_region} --project ${var.project_id}${var.create_gke && var.gke_enable_private_endpoint ? " --internal-ip" : ""}"
}

output "n8n_kube_namespace" {
  description = "Kubernetes namespace n8n is deployed into."
  value       = local.effective_namespace
}

# ── Service and route contract (build a customer-managed ingress from these) ──

output "n8n_main_service_name" {
  description = "Kubernetes Service name that serves n8n's main UI/API traffic."
  value       = local.effective_main_service_name
}

output "n8n_webhook_service_name" {
  description = "Kubernetes Service name that serves n8n's webhook traffic."
  value       = local.effective_webhook_service_name
}

output "n8n_service_port" {
  description = "Port both the main and webhook Services listen on."
  value       = local.effective_service_port
}

output "n8n_main_route_prefixes" {
  description = "Path prefixes that must route to n8n_main_service_name."
  value       = local.effective_main_route_prefixes
}

output "n8n_webhook_route_prefixes" {
  description = "Path prefixes that must route to n8n_webhook_service_name rather than n8n_main_service_name. The main pods run with production webhooks disabled and serve none of these, so a request that reaches them never runs a workflow (a POST can return 404, and a GET that accepts HTML can return the editor page with a 200): /webhook, /webhook-waiting, /form, /form-waiting, /mcp, and the Slack and Telegram human-in-the-loop callbacks /webhook-waiting-slack and /webhook-waiting-telegram. The two callbacks are separate paths that the /webhook-waiting prefix does not match."
  value       = local.effective_webhook_route_prefixes
}

output "n8n_ingress_hosts" {
  description = "Effective hostnames n8n serves the full main/webhook route set on: n8n_fqdn followed by every configured n8n_additional_domains entry, normalized to lowercase. Populated the same way regardless of create_ingress, so a customer-managed ingress can route the same hostnames the module would."
  value       = local.n8n_effective_ingress_hosts
}

# ── Infrastructure-only mode (create_kubernetes_resources = false) ────────────
# What an operator needs to install n8n themselves. All of these resolve in the
# default mode too, so the same values can be read there.

output "n8n_helm_values" {
  description = "The exact Helm values the module passes to its own helm_release.n8n, as a YAML document: pipe `terraform output -raw n8n_helm_values` to `helm upgrade --install --values -`. Use it with create_kubernetes_resources = false, where the module installs nothing and the operator installs the chart from n8n_chart_repository at n8n_chart_version. Its content follows n8n_chart_version. Sensitive: it carries Redis and PostgreSQL endpoints and Secret names. The values reference Secrets the operator must create first; see docs/infrastructure-only.md."
  value       = yamlencode(local.n8n_helm_values)
  sensitive   = true

  # Twins of the two preconditions on helm_release.n8n (n8n.tf), which has no
  # instance with create_kubernetes_resources = false. Applied only then, so
  # the default mode reports each failure once, on the release. Keep the pairs
  # in step.
  precondition {
    condition     = var.create_kubernetes_resources || (length(var.n8n_worker_pools) > 0 ? local.n8n_chart_renders_worker_pools : true)
    error_message = local.n8n_worker_pools_chart_error
  }

  precondition {
    condition     = var.create_kubernetes_resources || local.n8n_image_ok_for_chart_2
    error_message = local.n8n_image_needs_n8n_3_error
  }
}

output "n8n_chart_repository" {
  description = "Helm chart repository the n8n chart is installed from (n8n_chart_repository). Pair with n8n_chart_version when installing from n8n_helm_values."
  value       = var.n8n_chart_repository
}

output "n8n_chart_version" {
  description = "Helm chart version the n8n_helm_values output was rendered for (n8n_chart_version). Install exactly this version."
  value       = var.n8n_chart_version
}

output "n8n_service_account_name" {
  description = "Kubernetes ServiceAccount the n8n pods run as, and the one the Workload Identity binding is made for. With create_kubernetes_resources = false and n8n_image_pull_secrets set, the operator must create this account (annotated iam.gke.io/gcp-service-account: <workload_identity_service_account>) with the image pull secrets attached, since the chart then does not create it. Without pull secrets the chart creates it."
  value       = local.n8n_service_account_name
}

output "n8n_secret_names" {
  description = "Built-in names of the Kubernetes Secrets the Helm values reference when the module owns them, and the names the operator must use with create_kubernetes_resources = false. Keys: core (key N8N_ENCRYPTION_KEY), license (license-key), db (password), redis (password), redis_auth (password; managed Memorystore AUTH), redis_username (username), redis_tls (ca.crt, tls), ca_bundle (ca.crt), s3 (accessSecret), task_runner_token (N8N_RUNNERS_AUTH_TOKEN). Only the ones the chosen inputs actually reference are read. This output does NOT follow a *_secret_ref / *_secret_name input: the Helm values reference a caller-supplied Secret by its own name and key, so create that Secret, not the built-in entry. See docs/infrastructure-only.md."
  value       = local.k8s_secret_names
}

output "static_ip_name" {
  description = "Name of the reserved global static address (static_ip), for the kubernetes.io/ingress.global-static-ip-name annotation on an operator-owned Ingress. Null when create_ingress = false."
  value       = var.create_ingress ? google_compute_global_address.lb[0].name : null
}

output "ssl_certificate_name" {
  description = "Name of the module-managed pre-shared SSL certificate, for the ingress.gcp.kubernetes.io/pre-shared-cert annotation on an operator-owned Ingress. Null unless create_ingress = true and tls_mode is custom or self_signed."
  value       = var.create_ingress && local.tls_preshared ? google_compute_ssl_certificate.n8n[0].name : null
}

output "cloud_armor_policy_name" {
  description = "Effective Cloud Armor security policy name the module's BackendConfig attaches (the module-created policy, or existing_cloud_armor_policy_name). Null when create_ingress = false or no policy applies."
  value       = local.effective_cloud_armor_policy_name
}

output "redis_auth_string" {
  description = "Memorystore AUTH string, for the operator-created n8n-redis-auth-secret (key password) with create_kubernetes_resources = false. Null unless create_redis_instance = true and redis_auth_enabled = true. Read it after apply, as examples/infrastructure-only pipes it into the Secret: on the apply that first turns AUTH on for an existing instance, the plan carries the provider's prior empty value, so a resource that plans an argument from this output in the same apply can fail with an inconsistent final plan."
  value       = var.create_redis_instance && var.redis_auth_enabled ? google_redis_instance.n8n[0].auth_string : null
  sensitive   = true
}

output "redis_server_ca_pem" {
  description = "Memorystore server CA certificate, for the operator-created n8n-redis-tls-secret (key ca.crt) with create_kubernetes_resources = false. Null unless module-managed Memorystore has in-transit encryption enabled."
  value       = local.manage_redis_tls_ca ? try(google_redis_instance.n8n[0].server_ca_certs[0].cert, null) : null
}

output "n8n_ca_bundle_pem" {
  description = "Contents of the n8n-ca-bundle-secret Secret (key ca.crt): n8n_extra_ca_pem, preceded by the Memorystore CA when that is managed. Null when n8n_extra_ca_pem is null. With create_kubernetes_resources = false the operator creates that Secret from this value."
  value       = local.n8n_extra_ca_enabled ? local.n8n_ca_bundle_pem : null
}

output "n8n_backendconfig_manifest" {
  description = "The BackendConfig (cloud.google.com/v1, n8n-backendconfig) the module applies, as YAML: session affinity, health check and the Cloud Armor policy. The chart's Services reference it by name. Apply it with create_kubernetes_resources = false. Null when create_ingress = false."
  value       = var.create_ingress ? local.n8n_backendconfig_yaml : null
}

output "n8n_frontendconfig_manifest" {
  description = "The FrontendConfig (networking.gke.io/v1beta1, n8n-frontendconfig) the module applies, as YAML: HTTPS redirect and SSL policy. The Ingress references it by annotation. Apply it with create_kubernetes_resources = false. Null when create_ingress = false."
  value       = var.create_ingress ? local.n8n_frontendconfig_yaml : null
}

output "n8n_managed_certificate_manifest" {
  description = "The ManagedCertificate (networking.gke.io/v1, n8n-managed-cert) the module applies, as YAML, covering every ingress host. The Ingress references it by annotation. Apply it with create_kubernetes_resources = false. Null unless create_ingress = true and tls_mode = google_managed."
  value       = var.create_ingress && var.tls_mode == "google_managed" ? local.n8n_managed_certificate_yaml : null
}

output "n8n_keda_trigger_authentication_manifest" {
  description = "The KEDA TriggerAuthentication (keda.sh/v1alpha1, n8n-redis-auth) the module applies, as YAML. The chart's worker ScaledObject references it by name. Apply it (after installing KEDA and creating the Secrets it names) with create_kubernetes_resources = false. Null unless n8n_worker_keda_enabled = true and Redis needs a password, an ACL username or a CA."
  value       = var.n8n_worker_keda_enabled && local.manage_redis_trigger_auth ? local.keda_trigger_authentication_yaml : null
  sensitive   = true
}

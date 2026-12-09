output "static_ip" {
  description = "LB static IP. Point n8n_fqdn at this if you are not letting the module manage Cloud DNS."
  value       = module.n8n.static_ip
}

output "n8n_url" {
  description = "URL n8n is served on once DNS resolves and the Ingress you install is serving."
  value       = module.n8n.n8n_url
}

output "kubectl_config_command" {
  description = "Command that configures kubectl for the cluster (README step 1)."
  value       = module.n8n.kubectl_config_command
}

output "n8n_kube_namespace" {
  description = "Namespace you create and install n8n into."
  value       = module.n8n.n8n_kube_namespace
}

# ── What you install n8n from (README steps 3-7) ─────────────────────────────

output "n8n_helm_values" {
  description = "Helm values for the n8n chart, exactly as the module would pass them to its own release. Sensitive."
  value       = module.n8n.n8n_helm_values
  sensitive   = true
}

output "n8n_chart_repository" {
  description = "Chart repository to install n8n from."
  value       = module.n8n.n8n_chart_repository
}

output "n8n_chart_version" {
  description = "Chart version the values were rendered for."
  value       = module.n8n.n8n_chart_version
}

output "n8n_secret_names" {
  description = "Names of the Kubernetes Secrets the Helm values reference, and their keys (see the module's output description)."
  value       = module.n8n.n8n_secret_names
}

output "n8n_service_account_name" {
  description = "ServiceAccount the n8n pods run as and the Workload Identity binding is made for."
  value       = module.n8n.n8n_service_account_name
}

output "workload_identity_service_account" {
  description = "Google service account the n8n pods impersonate via Workload Identity."
  value       = module.n8n.workload_identity_service_account
}

output "n8n_backendconfig_manifest" {
  description = "BackendConfig manifest to apply."
  value       = module.n8n.n8n_backendconfig_manifest
}

output "n8n_frontendconfig_manifest" {
  description = "FrontendConfig manifest to apply."
  value       = module.n8n.n8n_frontendconfig_manifest
}

output "n8n_managed_certificate_manifest" {
  description = "ManagedCertificate manifest to apply."
  value       = module.n8n.n8n_managed_certificate_manifest
}

output "n8n_keda_trigger_authentication_manifest" {
  description = "KEDA TriggerAuthentication manifest to apply."
  value       = module.n8n.n8n_keda_trigger_authentication_manifest
  sensitive   = true
}

output "static_ip_name" {
  description = "Name of the reserved global address, for the Ingress's global-static-ip-name annotation."
  value       = module.n8n.static_ip_name
}

# ── Values for the Secrets you create (README step 3) ────────────────────────

output "n8n_database_password" {
  description = "Cloud SQL password for the n8n-enterprise-db-secret Secret."
  value       = module.n8n.n8n_database_password
  sensitive   = true
}

output "redis_auth_string" {
  description = "Memorystore AUTH string for the n8n-redis-auth-secret Secret."
  value       = module.n8n.redis_auth_string
  sensitive   = true
}

output "redis_server_ca_pem" {
  description = "Memorystore server CA for the n8n-redis-tls-secret Secret."
  value       = module.n8n.redis_server_ca_pem
}

output "n8n_ca_bundle_pem" {
  description = "Contents of the n8n-ca-bundle-secret Secret, or null."
  value       = module.n8n.n8n_ca_bundle_pem
}

output "gcs_hmac_secret" {
  description = "GCS HMAC secret for the n8n-s3-secret Secret."
  value       = module.n8n.gcs_hmac_secret
  sensitive   = true
}

# ── Ownership-neutral coordinates consumed by tests/scripts/smoke-test.sh ────

output "redis_host" {
  description = "Effective Redis host (module-managed Memorystore or external)."
  value       = module.n8n.redis_host
}

output "redis_tls_enabled" {
  description = "Whether the effective Redis connection uses TLS."
  value       = module.n8n.redis_tls_enabled
}

output "redis_exporter_service_name" {
  description = "Redis exporter metrics Service name. Always null here: the exporter is a Kubernetes resource."
  value       = module.n8n.redis_exporter_service_name
}

output "gcs_bucket_name" {
  description = "Effective GCS bucket for n8n binary data."
  value       = module.n8n.gcs_bucket_name
}

output "n8n_main_service_name" {
  description = "Kubernetes Service serving n8n main UI/API traffic."
  value       = module.n8n.n8n_main_service_name
}

output "n8n_webhook_service_name" {
  description = "Kubernetes Service serving n8n webhook traffic."
  value       = module.n8n.n8n_webhook_service_name
}

output "n8n_service_port" {
  description = "Port the main and webhook Services listen on."
  value       = module.n8n.n8n_service_port
}

output "n8n_main_route_prefixes" {
  description = "Path prefixes that must route to the main Service."
  value       = module.n8n.n8n_main_route_prefixes
}

output "n8n_webhook_route_prefixes" {
  description = "Path prefixes that must route to the webhook Service."
  value       = module.n8n.n8n_webhook_route_prefixes
}

output "n8n_ingress_hosts" {
  description = "Effective hostnames n8n serves (n8n_fqdn plus n8n_additional_domains)."
  value       = module.n8n.n8n_ingress_hosts
}

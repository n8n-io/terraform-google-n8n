variable "project_id" {
  description = "GCP project ID."
  type        = string
}

variable "gcp_region" {
  description = "GCP region (e.g. us-east4, us-east1, europe-west1)."
  type        = string
  default     = "us-east4"
}

variable "gcs_location" {
  description = "GCS bucket location for binary storage. Keep it near gcp_region (e.g. US for a us-* region, EU for europe-*)."
  type        = string
  default     = "US"
}

variable "friendly_name_prefix" {
  description = "Prefix used to derive the name of every Google Cloud resource the module creates."
  type        = string
  default     = "dev"
}

variable "n8n_fqdn" {
  description = "Hostname n8n is served on."
  type        = string
}

variable "n8n_license_key" {
  description = "n8n Enterprise license activation key. Must carry feat:workerPools (see README.md); multi-main additionally needs feat:multipleMainInstances."
  type        = string
  sensitive   = true
}

variable "n8n_image_tag" {
  description = "n8n image tag to deploy, passed straight through to the module's n8n_image_tag. Required by this example (no default): the module's own chart-major-2 requirement needs n8n 3.x (not just worker pools' own 2.39.0 floor for N8N_WORKER_POOLS_ENABLED/N8N_WORKER_POOL_NAME), and the chart's own default tag (its appVersion) may sit below either floor, so pin explicitly above both. See README.md."
  type        = string
}

variable "cloud_dns_zone_name" {
  description = "Google Cloud DNS managed-zone name for n8n_fqdn. Empty means you manage the A-record yourself against the static_ip output."
  type        = string
  default     = ""
}

variable "n8n_main_hpa_min_replicas" {
  description = "Minimum replica count for n8n main pods, passed straight through to the module's own n8n_main_hpa_min_replicas. Leave null (the default) to use the module's default of 2 (multi-main, needs feat:multipleMainInstances on top of feat:workerPools). Set to 1 to run single-main queue mode instead."
  type        = number
  default     = null
}

variable "manage_sa_key_org_policy" {
  description = "Opt-in: let Terraform turn OFF iam.disableServiceAccountKeyCreation for this project so the GCS HMAC key can be created. Requires roles/orgpolicy.policyAdmin. Default false; disable the policy out-of-band otherwise."
  type        = bool
  default     = false
}

# ── Backup tuning passthrough ──────────────────────────────────────────────
variable "postgres_backup_retained_backups" {
  description = "Number of automated backups Cloud SQL retains. Null (the default) preserves the provider's own default retention. Passed straight through to the module's postgres_backup_retained_backups."
  type        = number
  default     = null
}

variable "postgres_transaction_log_retention_days" {
  description = "Days of transaction logs Cloud SQL retains for point-in-time recovery. Null (the default) preserves the provider's own default. Passed straight through to the module's postgres_transaction_log_retention_days."
  type        = number
  default     = null
}

variable "n8n_additional_domains" {
  description = "Additional hostnames to give the full main/webhook route set alongside n8n_fqdn. Passed straight through to the module's n8n_additional_domains. Default empty (no aliases)."
  type        = list(string)
  default     = []
}

# ── Node capacity ────────────────────────────────────────────────────────────
# See main.tf's comment on gke_node_max_per_zone for the arithmetic behind the
# default bump from the module's own default of 4.
variable "gke_node_max_per_zone" {
  description = "Autoscaling maximum GKE nodes per zone, passed straight through to the module's gke_node_max_per_zone. The three worker pools this example declares are additional autoscalers on the same node pool, not a redistribution of the ceilings already there, so this defaults higher than the module's own default of 4. See main.tf."
  type        = number
  default     = 6
}

# ── Worker pools (EARLY ALPHA) ───────────────────────────────────────────────

variable "n8n_chart_version" {
  description = "n8n Helm chart version to deploy, passed to the module's n8n_chart_version. Required by this example because the module default does not carry queueMode.workerGroups, and its values schema rejects the key. Must also be chart major 2 or higher (e.g. 2.0.0-preview.workerpools.1), enforced by the validation below: the module requires it for every deployment, not just this example, since a chart 1.x silently ignores the chart 2.0 env.shared/env.worker values this module sends and n8n would start misconfigured. No chart 2.x build of preview/worker-pools exists yet, so this example cannot currently be deployed; pin the first release that carries the feature once it exists, or a chart 2.x prerelease build (a prerelease whose identifier contains \"workerpools\", published to n8n_chart_repository's default via n8n-io/n8n-hosting's Preview chart GitHub Action, or to a registry you control) once one is published. An existing n8n_worker_pools deployment cannot upgrade its module pin past 0.2.0 until then: n8n_chart_version's chart-major-2 requirement is unconditional, so the 0.2.0-era 1.11.0-based preview chart now fails plan outright on this module version. See README.md, \"Getting a chart that renders pools\"."
  type        = string
  nullable    = false

  validation {
    # Mirrors the module's own n8n_chart_version format validation: SemVer
    # 2 with optional prerelease and build-metadata segments, so a version
    # the module accepts is never rejected one level up.
    condition     = can(regex("^(0|[1-9][0-9]*)\\.(0|[1-9][0-9]*)\\.(0|[1-9][0-9]*)(-(0|[1-9][0-9]*|[0-9]*[a-zA-Z-][0-9a-zA-Z-]*)(\\.(0|[1-9][0-9]*|[0-9]*[a-zA-Z-][0-9a-zA-Z-]*))*)?(\\+[0-9a-zA-Z-]+(\\.[0-9a-zA-Z-]+)*)?$", var.n8n_chart_version))
    error_message = "n8n_chart_version must be an exact SemVer 2 version such as \"2.0.0\" or \"2.0.0-preview.workerpools.1\". Helm resolves chart versions literally here, so a range (\">= 1.10\", \"~1.10.0\"), a leading \"v\", a floating tag, a leading-zero numeric component, or an empty dot-separated prerelease identifier is not accepted."
  }

  validation {
    # Keep in sync with the module root's n8n_chart_version validation.
    # Guarded by the SemVer-format validation above, same reasoning as there.
    condition     = can(regex("^(0|[1-9][0-9]*)\\.(0|[1-9][0-9]*)\\.(0|[1-9][0-9]*)(-(0|[1-9][0-9]*|[0-9]*[a-zA-Z-][0-9a-zA-Z-]*)(\\.(0|[1-9][0-9]*|[0-9]*[a-zA-Z-][0-9a-zA-Z-]*))*)?(\\+[0-9a-zA-Z-]+(\\.[0-9a-zA-Z-]+)*)?$", var.n8n_chart_version)) ? tonumber(split(".", var.n8n_chart_version)[0]) >= 2 : true
    error_message = "n8n_chart_version must be chart major 2 or higher. The module requires it for every deployment (see the root module's own n8n_chart_version validation), and this example additionally needs a chart that renders queueMode.workerGroups on top of it."
  }

  validation {
    # Keep in sync with the module root's 2.0.0-rc.N rejection, so an
    # unsupported pin fails at this example's own input boundary.
    condition     = !can(regex("^2\\.0\\.0-rc\\.", var.n8n_chart_version))
    error_message = "n8n_chart_version 2.0.0-rc.N is a release candidate the module does not support: its values target the stable 2.0.0 chart, which the candidates do not render correctly. Use a chart 2.x worker-pools preview build such as 2.0.0-preview.workerpools.1."
  }
}

variable "n8n_chart_repository" {
  description = "Helm chart repository the module pulls the n8n chart from, passed to the module's n8n_chart_repository. The default is the module's own default, the public upstream registry, which is right both once a released chart renders pools and while using an official prerelease build published there. Only override this to point at a registry you control, e.g. Artifact Registry, if you packaged and pushed a preview build yourself."
  type        = string
  default     = "oci://ghcr.io/n8n-io/n8n-helm-chart"
}

variable "n8n_worker_pools_chart_verified" {
  description = "Attests that n8n_chart_version renders queueMode.workerGroups, passed straight through to the module's n8n_worker_pools_chart_verified. Only needed for a chart version that is not a worker-pools preview build (a numbered release or generic prerelease on a private mirror you have already verified); a prerelease whose identifier contains \"workerpools\" is taken at your word from the version string itself. Leave false (the default) while pinning the official preview build."
  type        = bool
  default     = false
}

variable "n8n_worker_keda_min_replicas" {
  description = "Minimum replicas for the chart's own unlabelled worker deployment (the default `jobs` queue), passed straight through to the module's n8n_worker_keda_min_replicas."
  type        = number
  default     = 1
}

variable "n8n_worker_keda_max_replicas" {
  description = "Maximum replicas for the chart's own unlabelled worker deployment, passed straight through to the module's n8n_worker_keda_max_replicas."
  type        = number
  default     = 10
}

# ── TLS-inspecting / TLS-terminating proxy passthrough ─────────────────────
variable "n8n_extra_ca_pem" {
  description = "PEM-encoded CA certificate(s) every n8n role should trust for outbound TLS, for a TLS-inspecting egress proxy or a private CA. Passed straight through to the module's n8n_extra_ca_pem. Certificates only, no private keys. Null (the default) adds nothing. See https://github.com/n8n-io/terraform-google-n8n/blob/main/docs/tls-proxy.md."
  type        = string
  default     = null
}

variable "n8n_proxy_hops" {
  description = "Number of trusted reverse-proxy hops in front of n8n (N8N_PROXY_HOPS), passed straight through to the module's n8n_proxy_hops. The Google Cloud load balancer appends two X-Forwarded-For entries, so it counts as 2, and one customer proxy in front of the module's ingress is 3. Too low a value attributes every request to the proxy's address. Admit only the proxy's egress addresses with the module's ingress_source_cidrs, which this example does not pass through (add it in main.tf); otherwise a client that bypasses the proxy can choose its own client IP. Null (the default) leaves n8n's own default. See https://github.com/n8n-io/terraform-google-n8n/blob/main/docs/tls-proxy.md."
  type        = number
  default     = null
}

variable "n8n_extra_env" {
  description = "Additional environment variables for the n8n container in every main, worker, and webhook-processor pod, passed straight through to the module's n8n_extra_env. Use it for HTTPS_PROXY, HTTP_PROXY and NO_PROXY behind an egress proxy (see https://github.com/n8n-io/terraform-google-n8n/blob/main/docs/tls-proxy.md). The module's input is meant for non-secret values, because values are stored in plain text in Terraform state and the Helm release. The documented exception is the credentials in an authenticated proxy URL. This example marks the variable sensitive to redact normal plan and apply output; values remain readable in Terraform state and the Helm release values."
  type = list(object({
    name  = string
    value = string
  }))
  default   = []
  sensitive = true
}

# ── Teardown controls (safe defaults) ────────────────────────────────────────
# To `terraform destroy`, first flip these and apply, then destroy.

variable "gke_deletion_protection" {
  description = "Block terraform destroy of the GKE cluster."
  type        = bool
  default     = true
}

variable "postgres_deletion_protection" {
  description = "Block terraform destroy of the Cloud SQL instance."
  type        = bool
  default     = true
}

variable "gcs_force_destroy" {
  description = "Allow terraform destroy to delete the (non-empty) GCS bucket."
  type        = bool
  default     = false
}

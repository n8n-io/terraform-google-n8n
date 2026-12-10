# Example: n8n on GKE (infrastructure-only)

Small-tier sizing, as [`../small`](../small), but Terraform provisions Google
Cloud only and makes no call to the Kubernetes API
(`create_kubernetes_resources = false`). This root configures no
`kubernetes`, `helm` or `kubectl` provider, so a first `apply` needs no cluster
endpoint, no kubeconfig and no token. You install KEDA and n8n yourself with
your own tooling (Helm, Argo CD, Flux); the steps below use `kubectl` and
`helm`.

Read [`docs/infrastructure-only.md`](../../docs/infrastructure-only.md) first:
it lists what the module still manages, what becomes yours, every Secret the
Helm values reference, and why this is for **new deployments only**. Setting
`create_kubernetes_resources = false` on a running deployment makes Terraform
uninstall n8n and delete the namespace and the Secrets it created.

## Prerequisites

- APIs: `container`, `sqladmin`, `redis`, `servicenetworking`, `compute`, `iam`, `cloudresourcemanager`, `storage` (and `dns` if `cloud_dns_zone_name` is set, and `orgpolicy` if `manage_sa_key_org_policy = true`).
- Org policy `iam.disableServiceAccountKeyCreation` OFF (GCS HMAC).
  Either disable it out-of-band, or set `manage_sa_key_org_policy = true` to have
  Terraform do it (needs `roles/orgpolicy.policyAdmin`).
- `gcloud auth application-default login`.
- Deployer IAM: `roles/iam.serviceAccountAdmin` (always: the Workload Identity
  binding), `resourcemanager.projects.setIamPolicy` through
  `roles/resourcemanager.projectIamAdmin` (`create_gke` and
  `create_postgres_instance` default to true), `roles/servicenetworking.networksAdmin`
  (`servicenetworking.services.addPeering`; `create_psa` defaults to true) and `storage.buckets.setIamPolicy`
  on the bucket (always; `roles/editor` covers a module-created bucket). See
  [the root README prerequisites](../../README.md) for the full list.
- `kubectl`, `helm`, `jq` and `openssl` on the machine that installs n8n, and
  cluster access for the identity that runs them (for example
  `roles/container.developer` or another IAM path, plus a Kubernetes RBAC
  binding where your cluster needs one). The module does not grant cluster
  access to an operator identity.

## Usage

```bash
cp terraform.tfvars.example terraform.tfvars   # then edit
terraform init
terraform apply
```

If `cloud_dns_zone_name` is empty, create the A-record yourself against the
`static_ip` output. Then install n8n:

### 1. Point `kubectl` at the cluster

A throwaway kubeconfig keeps your own `~/.kube/config` untouched:

```bash
export KUBECONFIG="$(mktemp)"
$(terraform output -raw kubectl_config_command)
NS="$(terraform output -raw n8n_kube_namespace)"
kubectl create namespace "$NS"
```

### 2. Install KEDA

Use the version of the module's `keda_chart_version` (default `2.21.0`; earlier
versions lack KEDA's fix for CVE-2026-77524):

```bash
helm upgrade --install keda keda --repo https://kedacore.github.io/charts \
  --version 2.21.0 --namespace keda --create-namespace --wait
```

### 3. Create the Secrets

The names and keys below are what the Helm values reference
(`terraform output n8n_secret_names`). Values are piped from Terraform outputs
or generated here, never written into a file in the repository.

```bash
# n8n encryption key. BACK THIS UP before you continue: losing it makes every
# stored credential unreadable, and the module does not hold a copy. $KEY lives
# only in this shell: save it in your password manager now (`printf '%s\n'
# "$KEY"` prints it once), or read it back later with
# kubectl -n "$NS" get secret n8n-enterprise-secrets \
#   -o jsonpath='{.data.N8N_ENCRYPTION_KEY}' | base64 -d
KEY="$(openssl rand -hex 32)"
printf '%s' "$KEY" | kubectl -n "$NS" create secret generic n8n-enterprise-secrets \
  --from-file=N8N_ENCRYPTION_KEY=/dev/stdin

# License activation key. n8n-license-secret / license-key unless you set
# n8n_license_key_secret_ref, in which case use its name and key.
LICENSE_SECRET=n8n-license-secret
LICENSE_FIELD=license-key
: "${N8N_LICENSE_KEY:?export N8N_LICENSE_KEY (your license activation key) first}"
printf '%s' "$N8N_LICENSE_KEY" | kubectl -n "$NS" create secret generic "$LICENSE_SECRET" \
  --from-file="$LICENSE_FIELD"=/dev/stdin

# Task-runner auth token.
openssl rand -hex 16 | tr -d '\n' | kubectl -n "$NS" create secret generic n8n-task-runner-token \
  --from-file=N8N_RUNNERS_AUTH_TOKEN=/dev/stdin

# Cloud SQL password.
terraform output -raw n8n_database_password | kubectl -n "$NS" create secret generic \
  n8n-enterprise-db-secret --from-file=password=/dev/stdin

# Redis AUTH and in-transit encryption are off in this example (it sets neither
# redis_auth_enabled nor redis_transit_encryption_enabled). Each output below
# is null, and `terraform output` errors, unless its own option is on in
# main.tf. Run only the block for the option you enabled.
#
# redis_auth_enabled = true:
#   terraform output -raw redis_auth_string | kubectl -n "$NS" create secret generic \
#     n8n-redis-auth-secret --from-file=password=/dev/stdin
#
# redis_transit_encryption_enabled = true:
#   terraform output -raw redis_server_ca_pem > /tmp/redis-ca.crt
#   kubectl -n "$NS" create secret generic n8n-redis-tls-secret \
#     --from-file=ca.crt=/tmp/redis-ca.crt --from-literal=tls=enable
#   rm /tmp/redis-ca.crt

# GCS HMAC secret for binary data.
terraform output -raw gcs_hmac_secret | kubectl -n "$NS" create secret generic \
  n8n-s3-secret --from-file=accessSecret=/dev/stdin
```

If you set `n8n_extra_ca_pem`, also create `n8n-ca-bundle-secret` with key
`ca.crt` from `terraform output -raw n8n_ca_bundle_pem`. If you set
`postgres_password_write_only = true` (not used here), `n8n_database_password`
is `null` and you supply the password yourself.

### 4. Apply the custom resources

The chart's Services reference the BackendConfig by name, the Ingress
references the FrontendConfig and ManagedCertificate, and the worker
ScaledObject references the TriggerAuthentication, so they must exist first.
Each output is the exact object the module would have applied:

```bash
terraform output -raw n8n_backendconfig_manifest | kubectl apply -f -
terraform output -raw n8n_frontendconfig_manifest | kubectl apply -f -
terraform output -raw n8n_managed_certificate_manifest | kubectl apply -f -
# Only when Redis needs a password or a CA: managed Memorystore with
# redis_auth_enabled or redis_transit_encryption_enabled, or an external Redis
# with redis_password_secret_ref (not used in this example). Otherwise the
# output is null, Terraform drops it from state, and `terraform output` errors
# with "Output not found"; there is nothing to apply:
# terraform output -raw n8n_keda_trigger_authentication_manifest | kubectl apply -f -
```

### 5. Install n8n

```bash
VALUES_FILE="$(mktemp)"   # mode 0600; the values can carry proxy credentials
terraform output -raw n8n_helm_values > "$VALUES_FILE"
helm upgrade --install n8n \
  "$(terraform output -raw n8n_chart_repository)/n8n" \
  --version "$(terraform output -raw n8n_chart_version)" \
  --namespace "$NS" --values "$VALUES_FILE" --wait --timeout 15m
rm -f "$VALUES_FILE"
```

This is for the default OCI repository. For an `https://` chart repository use
`--repo "$(terraform output -raw n8n_chart_repository)"` with chart name `n8n`.

This example does not forward `n8n_image_pull_secrets`. If you add that
passthrough to your own root, the chart stops creating the ServiceAccount and
you create it yourself with the Workload Identity annotation; see
[ServiceAccount and Workload Identity](../../docs/infrastructure-only.md#serviceaccount-and-workload-identity).

### 6. Create the Ingress

Build it from the module's outputs so the hosts, routes and Services cannot
drift from what the module computes. Webhook paths come first (they must reach
the webhook processors; main pods serve none of them). The prefixes assume
n8n's default endpoint names: if you override an endpoint through
`n8n_extra_env`, route the matching paths too, including the `-slack` and
`-telegram` callbacks of the waiting endpoint:

```bash
jq -n \
  --arg ns "$NS" \
  --arg ip "$(terraform output -raw static_ip_name)" \
  --arg main "$(terraform output -raw n8n_main_service_name)" \
  --arg hook "$(terraform output -raw n8n_webhook_service_name)" \
  --argjson port "$(terraform output -raw n8n_service_port)" \
  --argjson hosts "$(terraform output -json n8n_ingress_hosts)" \
  --argjson hookpaths "$(terraform output -json n8n_webhook_route_prefixes)" \
  --argjson mainpaths "$(terraform output -json n8n_main_route_prefixes)" '
  def paths($list; $svc): [$list[] | {path: ., pathType: "Prefix",
    backend: {service: {name: $svc, port: {number: $port}}}}];
  {apiVersion: "networking.k8s.io/v1", kind: "Ingress",
   metadata: {name: "n8n-ingress", namespace: $ns, annotations: {
     "kubernetes.io/ingress.class": "gce",
     "kubernetes.io/ingress.global-static-ip-name": $ip,
     "networking.gke.io/v1beta1.FrontendConfig": "n8n-frontendconfig",
     "networking.gke.io/managed-certificates": "n8n-managed-cert"}},
   spec: {rules: [$hosts[] as $h | {host: $h, http: {paths:
     (paths($hookpaths; $hook) + paths($mainpaths; $main))}}]}}' \
  | kubectl apply -f -
```

This example uses `tls_mode = "google_managed"` and does not pass `tls_mode`
through. With `custom` or `self_signed` in your own root, replace the
`managed-certificates` annotation with
`ingress.gcp.kubernetes.io/pre-shared-cert: <ssl_certificate_name output>`.

Optional, as the module would create them: a CPU HorizontalPodAutoscaler for the
`n8n-webhook-processor` Deployment and PodDisruptionBudgets
(`maxUnavailable: 1`) for the webhook processors and workers. See
[`docs/infrastructure-only.md`](../../docs/infrastructure-only.md#optional-objects).

### 7. Verify

The Google-managed certificate provisions once the A-record points at
`static_ip` (a few minutes). Then run
`../../tests/scripts/smoke-test.sh` (see
[`tests/scripts/README.md`](../../tests/scripts/README.md)) from this
directory, with `N8N_API_KEY` set. Keep the key in a `.env` in this directory:
it takes precedence over a `tests/scripts/.env` left over from another
deployment.

Expect one smoke-test warning, `HPA 'n8n-webhook-processor' not found`,
unless you created the optional webhook HorizontalPodAutoscaler
([`docs/infrastructure-only.md`](../../docs/infrastructure-only.md#optional-objects)).
The module creates it only when it owns the Kubernetes resources.

### Teardown

Terraform cannot sequence the Ingress it does not own, and the Google Cloud
load balancer must be gone before the static IP, the Cloud Armor policy and the
VPC can be deleted. Delete what you installed first, then destroy:

```bash
kubectl -n "$NS" delete ingress n8n-ingress
# Wait until the load balancer is released (forwarding rules and backend
# services for this Ingress no longer exist), typically a minute or two.
helm -n "$NS" uninstall n8n
# Delete the n8n namespace while KEDA still runs: the TriggerAuthentication
# carries a KEDA finalizer, and without the operator the namespace sticks in
# Terminating.
kubectl delete namespace "$NS"
helm -n keda uninstall keda
kubectl delete namespace keda
terraform apply -var gke_deletion_protection=false \
  -var postgres_deletion_protection=false -var gcs_force_destroy=true
terraform destroy
```

See [`docs/destroy-cleanup.md`](../../docs/destroy-cleanup.md).

## Production considerations

This example's defaults favor protection against accidental teardown over easy teardown (`terraform destroy` needs the overrides shown in [Teardown](#teardown)). Before running this against a real workload, review:

- `postgres_deletion_protection` (default `true`) blocks `terraform destroy` of the Cloud SQL instance.
- `postgres_backup_retained_backups` / `postgres_transaction_log_retention_days` (both default `null`, meaning "Cloud SQL's own default") let you raise backup/PITR retention beyond the provider default.
- `gcs_force_destroy` (default `false`) blocks `terraform destroy` from deleting a non-empty GCS bucket.
- The n8n encryption key, license key and task-runner token are yours: Terraform holds none of them. Back up the encryption key before the first start.

See [`docs/destroy-cleanup.md`](../../docs/destroy-cleanup.md) for the full teardown sequence, including why a retained snapshot or bucket becomes unrecoverable once a module-managed Cloud KMS key finishes its deletion window.

<!-- BEGIN_TF_DOCS -->
## Requirements

| Name | Version |
| ---- | ------- |
| <a name="requirement_terraform"></a> [terraform](#requirement\_terraform) | >= 1.13 |
| <a name="requirement_google"></a> [google](#requirement\_google) | ~> 8.0 |
| <a name="requirement_google-beta"></a> [google-beta](#requirement\_google-beta) | ~> 8.0 |
| <a name="requirement_helm"></a> [helm](#requirement\_helm) | ~> 3.0 |
| <a name="requirement_kubectl"></a> [kubectl](#requirement\_kubectl) | ~> 1.14 |
| <a name="requirement_kubernetes"></a> [kubernetes](#requirement\_kubernetes) | ~> 3.0 |

## Providers

No providers.

## Modules

| Name | Source | Version |
| ---- | ------ | ------- |
| <a name="module_n8n"></a> [n8n](#module\_n8n) | ../.. | n/a |

## Resources

No resources.

## Inputs

| Name | Description | Type | Default | Required |
| ---- | ----------- | ---- | ------- | :------: |
| <a name="input_cloud_dns_zone_name"></a> [cloud\_dns\_zone\_name](#input\_cloud\_dns\_zone\_name) | Google Cloud DNS managed-zone name for n8n\_fqdn. Empty means you manage the A-record yourself against the static\_ip output. | `string` | `""` | no |
| <a name="input_friendly_name_prefix"></a> [friendly\_name\_prefix](#input\_friendly\_name\_prefix) | Prefix used to derive the name of every Google Cloud resource the module creates. | `string` | `"dev"` | no |
| <a name="input_gcp_region"></a> [gcp\_region](#input\_gcp\_region) | GCP region (e.g. us-east4, us-east1, europe-west1). | `string` | `"us-east4"` | no |
| <a name="input_gcs_force_destroy"></a> [gcs\_force\_destroy](#input\_gcs\_force\_destroy) | Allow terraform destroy to delete the (non-empty) GCS bucket. | `bool` | `false` | no |
| <a name="input_gcs_location"></a> [gcs\_location](#input\_gcs\_location) | GCS bucket location for binary storage. Keep it near gcp\_region (e.g. US for a us-* region, EU for europe-*). | `string` | `"US"` | no |
| <a name="input_gke_deletion_protection"></a> [gke\_deletion\_protection](#input\_gke\_deletion\_protection) | Block terraform destroy of the GKE cluster. | `bool` | `true` | no |
| <a name="input_manage_sa_key_org_policy"></a> [manage\_sa\_key\_org\_policy](#input\_manage\_sa\_key\_org\_policy) | Opt-in: let Terraform turn OFF iam.disableServiceAccountKeyCreation for this project so the GCS HMAC key can be created. Requires roles/orgpolicy.policyAdmin. Default false; disable the policy out-of-band otherwise. | `bool` | `false` | no |
| <a name="input_n8n_additional_domains"></a> [n8n\_additional\_domains](#input\_n8n\_additional\_domains) | Additional hostnames to give the full main/webhook route set alongside n8n\_fqdn. Passed straight through to the module's n8n\_additional\_domains. Default empty (no aliases). | `list(string)` | `[]` | no |
| <a name="input_n8n_extra_ca_pem"></a> [n8n\_extra\_ca\_pem](#input\_n8n\_extra\_ca\_pem) | PEM-encoded CA certificate(s) every n8n role should trust for outbound TLS, for a TLS-inspecting egress proxy or a private CA. Passed straight through to the module's n8n\_extra\_ca\_pem. Certificates only, no private keys. Null (the default) adds nothing. See https://github.com/n8n-io/terraform-google-n8n/blob/main/docs/tls-proxy.md. | `string` | `null` | no |
| <a name="input_n8n_extra_env"></a> [n8n\_extra\_env](#input\_n8n\_extra\_env) | Additional environment variables for the n8n container in every main, worker, and webhook-processor pod, passed straight through to the module's n8n\_extra\_env. Use it for HTTPS\_PROXY, HTTP\_PROXY and NO\_PROXY behind an egress proxy (see https://github.com/n8n-io/terraform-google-n8n/blob/main/docs/tls-proxy.md). The module's input is meant for non-secret values, because values are stored in plain text in Terraform state and the Helm values. The documented exception is the credentials in an authenticated proxy URL. This example marks the variable sensitive to redact normal plan and apply output; values remain readable in Terraform state and in the n8n\_helm\_values output. | <pre>list(object({<br/>    name  = string<br/>    value = string<br/>  }))</pre> | `[]` | no |
| <a name="input_n8n_fqdn"></a> [n8n\_fqdn](#input\_n8n\_fqdn) | Hostname n8n is served on. | `string` | n/a | yes |
| <a name="input_n8n_image_tag"></a> [n8n\_image\_tag](#input\_n8n\_image\_tag) | n8n image tag to deploy, passed straight through to the module's n8n\_image\_tag. Null (the default) keeps the chart's own default tag: its appVersion, which only moves when the module's n8n\_chart\_version does. Pin a concrete version (for example "3.4.1") to upgrade n8n independently of the chart. | `string` | `null` | no |
| <a name="input_n8n_license_key_secret_ref"></a> [n8n\_license\_key\_secret\_ref](#input\_n8n\_license\_key\_secret\_ref) | Caller-managed Kubernetes Secret (name and key) in the n8n namespace holding the n8n Enterprise license activation key, passed through to the module's n8n\_license\_key\_secret\_ref. You create this Secret yourself (README step 3): in infrastructure-only mode the module creates no Kubernetes Secret, so a literal license key is not accepted. Null (the default) leaves the module's fixed Secret name n8n-license-secret with the key license-key, which you create without setting this input at all. | <pre>object({<br/>    name = string<br/>    key  = optional(string, "license-key")<br/>  })</pre> | `null` | no |
| <a name="input_n8n_main_hpa_min_replicas"></a> [n8n\_main\_hpa\_min\_replicas](#input\_n8n\_main\_hpa\_min\_replicas) | Minimum replica count for n8n main pods, passed straight through to the module's own n8n\_main\_hpa\_min\_replicas. Leave null (the default) to use the module's default of 2 (multi-main). Set to 1 to run single-main queue mode instead; see the module's n8n\_main\_hpa\_enabled description for the required license edition and maintenance implications. | `number` | `null` | no |
| <a name="input_n8n_proxy_hops"></a> [n8n\_proxy\_hops](#input\_n8n\_proxy\_hops) | Number of trusted reverse-proxy hops in front of n8n (N8N\_PROXY\_HOPS), passed straight through to the module's n8n\_proxy\_hops. The Google Cloud load balancer appends two X-Forwarded-For entries, so it counts as 2, and one customer proxy in front of the module's ingress is 3. Too low a value attributes every request to the proxy's address. Admit only the proxy's egress addresses with the module's ingress\_source\_cidrs, which this example does not pass through (add it in main.tf); otherwise a client that bypasses the proxy can choose its own client IP. Null (the default) leaves n8n's own default. See https://github.com/n8n-io/terraform-google-n8n/blob/main/docs/tls-proxy.md. | `number` | `null` | no |
| <a name="input_postgres_backup_retained_backups"></a> [postgres\_backup\_retained\_backups](#input\_postgres\_backup\_retained\_backups) | Number of automated backups Cloud SQL retains. Null (the default) preserves the provider's own default retention. Passed straight through to the module's postgres\_backup\_retained\_backups. | `number` | `null` | no |
| <a name="input_postgres_deletion_protection"></a> [postgres\_deletion\_protection](#input\_postgres\_deletion\_protection) | Block terraform destroy of the Cloud SQL instance. | `bool` | `true` | no |
| <a name="input_postgres_transaction_log_retention_days"></a> [postgres\_transaction\_log\_retention\_days](#input\_postgres\_transaction\_log\_retention\_days) | Days of transaction logs Cloud SQL retains for point-in-time recovery. Null (the default) preserves the provider's own default. Passed straight through to the module's postgres\_transaction\_log\_retention\_days. | `number` | `null` | no |
| <a name="input_project_id"></a> [project\_id](#input\_project\_id) | GCP project ID. | `string` | n/a | yes |

## Outputs

| Name | Description |
| ---- | ----------- |
| <a name="output_gcs_bucket_name"></a> [gcs\_bucket\_name](#output\_gcs\_bucket\_name) | Effective GCS bucket for n8n binary data. |
| <a name="output_gcs_hmac_secret"></a> [gcs\_hmac\_secret](#output\_gcs\_hmac\_secret) | GCS HMAC secret for the n8n-s3-secret Secret. |
| <a name="output_kubectl_config_command"></a> [kubectl\_config\_command](#output\_kubectl\_config\_command) | Command that configures kubectl for the cluster (README step 1). |
| <a name="output_n8n_backendconfig_manifest"></a> [n8n\_backendconfig\_manifest](#output\_n8n\_backendconfig\_manifest) | BackendConfig manifest to apply. |
| <a name="output_n8n_ca_bundle_pem"></a> [n8n\_ca\_bundle\_pem](#output\_n8n\_ca\_bundle\_pem) | Contents of the n8n-ca-bundle-secret Secret, or null. |
| <a name="output_n8n_chart_repository"></a> [n8n\_chart\_repository](#output\_n8n\_chart\_repository) | Chart repository to install n8n from. |
| <a name="output_n8n_chart_version"></a> [n8n\_chart\_version](#output\_n8n\_chart\_version) | Chart version the values were rendered for. |
| <a name="output_n8n_database_password"></a> [n8n\_database\_password](#output\_n8n\_database\_password) | Cloud SQL password for the n8n-enterprise-db-secret Secret. |
| <a name="output_n8n_frontendconfig_manifest"></a> [n8n\_frontendconfig\_manifest](#output\_n8n\_frontendconfig\_manifest) | FrontendConfig manifest to apply. |
| <a name="output_n8n_helm_values"></a> [n8n\_helm\_values](#output\_n8n\_helm\_values) | Helm values for the n8n chart, exactly as the module would pass them to its own release. Sensitive. |
| <a name="output_n8n_ingress_hosts"></a> [n8n\_ingress\_hosts](#output\_n8n\_ingress\_hosts) | Effective hostnames n8n serves (n8n\_fqdn plus n8n\_additional\_domains). |
| <a name="output_n8n_keda_trigger_authentication_manifest"></a> [n8n\_keda\_trigger\_authentication\_manifest](#output\_n8n\_keda\_trigger\_authentication\_manifest) | KEDA TriggerAuthentication manifest to apply. |
| <a name="output_n8n_kube_namespace"></a> [n8n\_kube\_namespace](#output\_n8n\_kube\_namespace) | Namespace you create and install n8n into. |
| <a name="output_n8n_main_route_prefixes"></a> [n8n\_main\_route\_prefixes](#output\_n8n\_main\_route\_prefixes) | Path prefixes that must route to the main Service. |
| <a name="output_n8n_main_service_name"></a> [n8n\_main\_service\_name](#output\_n8n\_main\_service\_name) | Kubernetes Service serving n8n main UI/API traffic. |
| <a name="output_n8n_managed_certificate_manifest"></a> [n8n\_managed\_certificate\_manifest](#output\_n8n\_managed\_certificate\_manifest) | ManagedCertificate manifest to apply. |
| <a name="output_n8n_secret_names"></a> [n8n\_secret\_names](#output\_n8n\_secret\_names) | Names of the Kubernetes Secrets the Helm values reference, and their keys (see the module's output description). |
| <a name="output_n8n_service_account_name"></a> [n8n\_service\_account\_name](#output\_n8n\_service\_account\_name) | ServiceAccount the n8n pods run as and the Workload Identity binding is made for. |
| <a name="output_n8n_service_port"></a> [n8n\_service\_port](#output\_n8n\_service\_port) | Port the main and webhook Services listen on. |
| <a name="output_n8n_url"></a> [n8n\_url](#output\_n8n\_url) | URL n8n is served on once DNS resolves and the Ingress you install is serving. |
| <a name="output_n8n_webhook_route_prefixes"></a> [n8n\_webhook\_route\_prefixes](#output\_n8n\_webhook\_route\_prefixes) | Path prefixes that must route to the webhook Service. |
| <a name="output_n8n_webhook_service_name"></a> [n8n\_webhook\_service\_name](#output\_n8n\_webhook\_service\_name) | Kubernetes Service serving n8n webhook traffic. |
| <a name="output_redis_auth_string"></a> [redis\_auth\_string](#output\_redis\_auth\_string) | Memorystore AUTH string for the n8n-redis-auth-secret Secret. |
| <a name="output_redis_exporter_service_name"></a> [redis\_exporter\_service\_name](#output\_redis\_exporter\_service\_name) | Redis exporter metrics Service name. Always null here: the exporter is a Kubernetes resource. |
| <a name="output_redis_host"></a> [redis\_host](#output\_redis\_host) | Effective Redis host (module-managed Memorystore or external). |
| <a name="output_redis_server_ca_pem"></a> [redis\_server\_ca\_pem](#output\_redis\_server\_ca\_pem) | Memorystore server CA for the n8n-redis-tls-secret Secret. |
| <a name="output_redis_tls_enabled"></a> [redis\_tls\_enabled](#output\_redis\_tls\_enabled) | Whether the effective Redis connection uses TLS. |
| <a name="output_static_ip"></a> [static\_ip](#output\_static\_ip) | LB static IP. Point n8n\_fqdn at this if you are not letting the module manage Cloud DNS. |
| <a name="output_static_ip_name"></a> [static\_ip\_name](#output\_static\_ip\_name) | Name of the reserved global address, for the Ingress's global-static-ip-name annotation. |
| <a name="output_workload_identity_service_account"></a> [workload\_identity\_service\_account](#output\_workload\_identity\_service\_account) | Google service account the n8n pods impersonate via Workload Identity. |
<!-- END_TF_DOCS -->

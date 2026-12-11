# Infrastructure-only mode

`create_kubernetes_resources = false` makes Terraform provision Google Cloud
resources only and **never call the Kubernetes API**. A cluster operator then
installs the controllers and n8n with their own tooling (Helm, Argo CD, Flux)
from the module's outputs. The default (`true`) is unchanged.

Use it when the identity that runs Terraform has no (or should have no) access
to the cluster, when a GitOps controller owns everything inside the cluster, or
when the cluster endpoint is private and unreachable from the Terraform runner.
The runnable walkthrough is [`examples/infrastructure-only`](../examples/infrastructure-only).

> **New deployments only.** Setting `create_kubernetes_resources = false` on a
> running deployment makes Terraform uninstall n8n, uninstall the module-managed
> KEDA release, and delete the namespace and the Secrets it created. There is no
> migration path. Flipping it back to `true` later is the same in reverse: the
> module creates its own Secrets and release and will collide with objects you
> installed under the same names.

## What the module still manages

Everything that does not depend on a Kubernetes object:

- the VPC and GKE cluster and node pool (or your existing cluster, per
  `create_gke`), Cloud SQL (`create_postgres_instance`), Memorystore
  (`create_redis_instance`), GCS and its HMAC key (`create_gcs_bucket`,
  `gcs_hmac_service_account_email`), Cloud KMS keys, and the Google service
  account with its `workloadIdentityUser` binding, each only as far as its own
  ownership switch says the module owns it;
- the global static IP, the Cloud DNS A-record(s) when `cloud_dns_zone_name` is
  set, the pre-shared SSL certificate for `tls_mode = custom` / `self_signed`,
  and the Cloud Armor policy the module creates for `ingress_source_cidrs` (an
  `existing_cloud_armor_policy_name` stays yours).

These stay governed by `create_ingress` and the DNS and TLS inputs.
`create_kubernetes_resources` does **not** override `create_ingress`: none of
them reads Kubernetes state (the static IP and the A-record are Google
resources; the BackendConfig only references the Cloud Armor policy by name).
With `create_ingress = false` they are dropped, exactly as today.

## What becomes yours

| Object | Today (default) | Infrastructure-only |
|---|---|---|
| KEDA release, pd-balanced StorageClass | `modules/controllers` | you install KEDA; the StorageClass is optional |
| Namespace | `create_namespace` | you create `n8n_kube_namespace` |
| Secrets | module-created from inputs | you create them (table below) |
| ServiceAccount | chart, or module with `n8n_image_pull_secrets` | chart, or you with `n8n_image_pull_secrets` |
| n8n Helm release | `helm_release.n8n` | you install it from `n8n_helm_values` |
| BackendConfig, FrontendConfig, ManagedCertificate | `kubectl_manifest` | you apply the `*_manifest` outputs |
| KEDA TriggerAuthentication | `kubectl_manifest` | you apply `n8n_keda_trigger_authentication_manifest` |
| Webhook HPA, PodDisruptionBudgets | module toggles | optional, [below](#optional-objects) |
| Ingress | `kubernetes_ingress_v1.n8n` | you create it from the outputs |
| Redis exporter | `redis_exporter_enabled` | not available; run your own |

The switch silently overrides `install_keda`, `create_pd_balanced_storage_class`,
`create_namespace`, `n8n_webhook_hpa_enabled`, `n8n_webhook_pdb_enabled`,
`n8n_worker_pdb_enabled`, `redis_exporter_enabled` and every toggle that creates
a Secret. Terraform cannot tell a default `true` from an explicit one, so there
is no warning. `redis_exporter_service_name` is `null`.

Inputs that configure n8n itself (`n8n_*`, `db_*`, `redis_*`, worker pools,
resources, proxy and TLS settings) keep their meaning: they shape the Helm values
you install. Inputs that configure Google Cloud resources keep following their
own inputs. The module does not grant cluster access to an operator identity
(`roles/container.developer`).

## Outputs you install from

| Output | Use |
|---|---|
| `n8n_helm_values` (sensitive) | the exact values the module passes to its own release; `helm upgrade --install --values` |
| `n8n_chart_repository`, `n8n_chart_version` | install exactly this chart version; the values follow it |
| `n8n_backendconfig_manifest`, `n8n_frontendconfig_manifest`, `n8n_managed_certificate_manifest`, `n8n_keda_trigger_authentication_manifest` | apply before the chart; `null` when the object would not exist |
| `n8n_secret_names` | the built-in Secret names the values reference (a `*_secret_ref` is not reflected here) |
| `n8n_service_account_name`, `workload_identity_service_account` | the account to create when you use pull secrets |
| `static_ip_name`, `ssl_certificate_name`, `cloud_armor_policy_name` | Ingress annotations and policy name |
| `n8n_ingress_hosts`, `n8n_main_route_prefixes`, `n8n_webhook_route_prefixes`, `n8n_main_service_name`, `n8n_webhook_service_name`, `n8n_service_port` | build the Ingress. The prefixes assume n8n's default endpoint names: if you override an endpoint through `n8n_extra_env`, route the matching paths too, including the `-slack` and `-telegram` callbacks of the waiting endpoint |
| `n8n_database_password`, `redis_auth_string`, `redis_server_ca_pem`, `n8n_ca_bundle_pem`, `gcs_hmac_secret` | contents of the Secrets you create |

`n8n_helm_values` carries the same two plan-time checks as the release it
replaces (a chart that renders `queueMode.workerGroups` for `n8n_worker_pools`;
an n8n 3.x image for chart 2.x), so a bad combination still fails the plan. The
image check reads only full `MAJOR.MINOR.PATCH` tags: an unversioned tag
(`stable`, `2`, `2.47`) or a null tag on a custom chart repository passes
without a version check, so pin a full n8n 3.x version.

## Controllers and cluster access

GKE provides node autoscaling and the Ingress controller itself, so KEDA is the
only controller the module would install. Install it before n8n: the values set
`keda.enabled`, so the chart renders a worker `ScaledObject`.

| Controller | Namespace | Chart the module would install |
|---|---|---|
| KEDA | `keda` | `keda` from `keda_chart_repository`, version `keda_chart_version` |

KEDA must be able to read Secrets in the n8n namespace when the
TriggerAuthentication exists, that is when Redis needs a password, an ACL
username or a CA: managed Memorystore with AUTH or in-transit encryption, or
an external Redis with `redis_password_secret_ref` or `redis_username` (it
references the password, username and Redis CA Secrets it needs). That is the KEDA chart's default. `existing_keda_prerequisites_attestation` is
not needed in this mode; setting it only raises a plan-time warning.

The identity that ran `terraform apply` is not granted any cluster role. An
operator with another identity needs access to the cluster (for example
`roles/container.developer`) and a network path to the control plane; see
`gke_control_plane_authorized_networks` and `gke_enable_private_endpoint`.

The Helm values are sensitive. Literal `n8n_extra_env` entries, and a literal
`n8n_otel_exporter_otlp_headers` or `n8n_log_streaming_destinations`, render
into them (chart 2.0 puts those in the n8n ConfigMap). Use the matching
`*_secret_ref` inputs, and check the values before committing them to a
repository that Argo CD or Flux reads.

`terraform init` still installs the `kubernetes`, `helm` and `kubectl`
providers because the module declares them. The calling configuration needs no
provider block for them and no cluster credentials. The two plan-time checks on
`n8n_helm_values` cover only the `n8n_chart_version` the module was given; it
cannot see which chart version the operator installs.

## Secrets you create

The Helm values reference these names. A `*_secret_ref` input replaces the
matching name and key with your own Secret, as it does in the default mode.
`n8n_secret_names` lists only the built-in defaults and does not follow a
`*_secret_ref`: for a referenced Secret, use the name and key you set in the
input.

| Secret | Keys | Source | Needed when |
|---|---|---|---|
| `n8n-enterprise-secrets` | `N8N_ENCRYPTION_KEY`. (The module's own core Secret also carries `N8N_HOST`, `N8N_PORT` and `N8N_PROTOCOL` for chart 1.x pods; chart 2.x, which this mode targets, reads only the key.) | you generate it (`openssl rand -hex 32`); **back it up**. When Cloud SQL is restored or cloned (`postgres_restore_*`, `postgres_clone_*`), use the original deployment's key instead, or the stored credentials are unreadable | always, unless `existing_n8n_core_secret_name` is set |
| `n8n-license-secret` (or the `n8n_license_key_secret_ref` name) | `license-key` (or the ref's key) | your license activation key | `n8n_license_key_secret_ref` is set, or neither license reference is (a literal `n8n_license_key` is rejected in this mode; no license input is required, as in the AWS and Azure modules) |
| the `n8n_license_cert_secret_ref` name | the ref's key (default `cert`), read as `N8N_LICENSE_CERT` | your base64-encoded offline license certificate | `n8n_license_cert_secret_ref` is set instead of the activation-key reference |
| `n8n-task-runner-token` | `N8N_RUNNERS_AUTH_TOKEN` | you generate it | `n8n_task_runners_enabled = true` (the default) |
| `n8n-enterprise-db-secret` | `password` | `n8n_database_password` output | managed Cloud SQL. External database: the Secret named by `n8n_database_password_secret_ref`, which you create |
| `n8n-redis-auth-secret` | `password` | `redis_auth_string` output | managed Memorystore with `redis_auth_enabled` |
| `n8n-redis-tls-secret` | `ca.crt`, `tls` (`enable`) | `redis_server_ca_pem` output | managed Memorystore with in-transit encryption |
| the `redis_password_secret_ref` name | the ref's key | your external Redis password | external Redis (a literal `redis_password` is rejected) |
| `n8n-redis-username-secret` | `username` | your external Redis username | external Redis with `redis_username` |
| `n8n-s3-secret` | `accessSecret` | `gcs_hmac_secret` output | module-created HMAC key. Bring-your-own HMAC: the Secret named by `gcs_hmac_secret_name`, which you create |
| `n8n-ca-bundle-secret` | `ca.crt` | `n8n_ca_bundle_pem` output | `n8n_extra_ca_pem` is set |

An offline license certificate is a local activation, not a renewal. In a fully
offline deployment, disable n8n's automatic license renewal, block egress to
n8n's license server, and request a replacement certificate before the current
one expires, then update the Secret.

The module rejects, in this mode, a literal `n8n_license_key` and
`n8n_encryption_key`. On the default path they populate module-created
Secrets; here no Secret exists to hold them, so they would only be written to
Terraform state. It also rejects the credentials it would otherwise copy into a
Secret on an external path: `redis_password` (external Redis),
`n8n_database_password` (external database) and `gcs_hmac_secret`
(bring-your-own HMAC key). This is a hard validation, not the warning the
repo uses for other ignored inputs. Those last three are ignored, not
rejected, on the module-managed paths. Use the matching `*_secret_ref` /
`*_secret_name` inputs. The `n8n_encryption_key` output is `null` in this mode.

`n8n_database_password` is `null` with `postgres_password_write_only = true`;
supply that password yourself.

## ServiceAccount and Workload Identity

The Google side is Terraform-owned and follows `n8n_service_account_name`
(`n8n_kube_svc_account`, plus `-pull` when `n8n_image_pull_secrets` is set). The
chart creates an annotated account unless pull secrets are set; then you create
`n8n_service_account_name` with the annotation
`iam.gke.io/gcp-service-account: <workload_identity_service_account>` and the
image pull secrets. A wrong name or a missing annotation silently falls back to
the node's identity ([`troubleshooting.md`](./troubleshooting.md)).

## Ingress

Keep the module's annotations and route contract:
`kubernetes.io/ingress.class: gce`, `kubernetes.io/ingress.global-static-ip-name`
(`static_ip_name`), `networking.gke.io/v1beta1.FrontendConfig:
n8n-frontendconfig`, and `networking.gke.io/managed-certificates:
n8n-managed-cert` (`tls_mode = google_managed`) or
`ingress.gcp.kubernetes.io/pre-shared-cert` (`ssl_certificate_name`). Route
every host in `n8n_ingress_hosts`: `n8n_webhook_route_prefixes` to
`n8n_webhook_service_name`, then `n8n_main_route_prefixes` to
`n8n_main_service_name`, on `n8n_service_port`. Generate the Ingress from those
outputs (the example README shows a `jq` one-liner) rather than copying path
lists: they change with the module. See [`ingress-options.md`](./ingress-options.md).
`ingress_annotations` has no effect in this mode (a plan-time warning says so):
put any extra annotations on your own Ingress.

A `ManagedCertificate` only provisions once DNS resolves to `static_ip`, which
the module's A-record provides when `cloud_dns_zone_name` is set. With DNS
managed elsewhere, create the A-record for every ingress host yourself, before
you apply the ManagedCertificate.

With `tls_mode = secret` the module neither creates nor attaches a
certificate: create the Secret named by `tls_secret_name` (type
`kubernetes.io/tls`) in `n8n_kube_namespace` and reference it from the `tls`
section of your Ingress, or HTTPS has no certificate.

## Optional objects

The module would create these with its defaults; adjust to your
`n8n_webhook_hpa_*` and PDB settings. The selectors are the labels the chart puts
on the Deployments' pods. The Helm release name (`n8n`) appears in the
`app.kubernetes.io/instance` label and in the HPA's `scaleTargetRef`
(`n8n-webhook-processor`), because the chart names Deployments after the
release: if you install under another name, change both in every object here,
or they match no pods. The manifests carry no `metadata.namespace`: apply them
with `kubectl -n <n8n_kube_namespace> apply -f -`, or they land in the wrong
namespace.

```yaml
apiVersion: autoscaling/v2
kind: HorizontalPodAutoscaler
metadata: { name: n8n-webhook-processor }
spec:
  scaleTargetRef: { apiVersion: apps/v1, kind: Deployment, name: n8n-webhook-processor }
  minReplicas: 2
  maxReplicas: 50
  metrics:
    - type: Resource
      resource: { name: cpu, target: { type: Utilization, averageUtilization: 65 } }
---
apiVersion: policy/v1
kind: PodDisruptionBudget
metadata: { name: n8n-webhook-processor }
spec:
  maxUnavailable: 1
  selector:
    matchLabels:
      app.kubernetes.io/name: n8n
      app.kubernetes.io/instance: n8n
      app.kubernetes.io/component: webhook-processor
---
apiVersion: policy/v1
kind: PodDisruptionBudget
metadata: { name: n8n-worker }
spec:
  maxUnavailable: 1
  selector:
    matchLabels:
      app.kubernetes.io/name: n8n
      app.kubernetes.io/instance: n8n
      app.kubernetes.io/component: worker
```

## Teardown

Delete the Ingress you installed and wait for the Google Cloud load balancer to
be released **before** `terraform destroy`. In the default mode the module
deletes the Ingress and pauses 60 seconds for the load balancer to release; with
an operator-owned Ingress it cannot, and the static IP, Cloud Armor policy and
VPC fail to delete while the load balancer still uses them. Then uninstall n8n,
delete the n8n namespace **while KEDA still runs** (the TriggerAuthentication
carries a KEDA finalizer, so the namespace sticks in `Terminating` once KEDA is
gone), uninstall KEDA, and follow [`destroy-cleanup.md`](./destroy-cleanup.md).

## What is and is not verified

The module's tests replace every provider with a mock. They show which
resources the module plans and what the values contain.

Live, on a real Google Cloud project (`us-east4`, chart 2.0.0):

- **Default mode, in-place upgrade.** `examples/small` was applied from `main`,
  then planned and applied from this change: 0 to add, change or destroy, with
  only the three `moved` notices. The Helm revision, pods, Secret
  resource versions, Ingress IP and values hash were unchanged, and
  `n8n_helm_values` and the BackendConfig, FrontendConfig and ManagedCertificate
  outputs matched the live release and objects.
- **Infrastructure-only mode.** `examples/infrastructure-only` created 31
  resources and none of them Kubernetes. The plan was empty before and after
  the operator install, `helm get values` matched `n8n_helm_values`, the pods
  became Ready, and HTTPS answered. Deleting the Ingress first let
  `terraform destroy` finish on its first run.

- **Redis AUTH, in-transit encryption, extra CA and pull secrets.** A second
  infrastructure-only deployment with `redis_auth_enabled`,
  `redis_transit_encryption_enabled`, `n8n_extra_ca_pem` and
  `n8n_image_pull_secrets`: the TriggerAuthentication manifest applied, the
  worker `ScaledObject` became Ready, the worker connected to Redis with AUTH
  and TLS, `NODE_EXTRA_CA_CERTS` pointed at the mounted bundle, the pods ran
  under the operator-created ServiceAccount, and `helm get values` matched
  `n8n_helm_values`.
- **Existing cluster (`create_gke = false`).** The plan and apply contained no
  Kubernetes object and no cluster, the existing cluster and its release were
  untouched, and the Workload Identity member named the operator's namespace.
  With the default `create_network = true` the new Cloud SQL and Memorystore
  landed in a separate VPC the pods could not reach; attach them to the
  cluster's own network (`create_network = false` with the `existing_*`
  network inputs, see
  [`customer-managed-infrastructure.md`](./customer-managed-infrastructure.md)).

The Terraform 1.13.0 floor passes the root suite and the example suites.
Everything the operator installs is verified only against chart 2.0.0.

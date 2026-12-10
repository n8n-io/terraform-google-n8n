## Context

Sources: terraform-aws-n8n #217 (merged 2026-12-04) and terraform-azurerm-n8n
#102 (merged 2026-12-09, a port of #217 with its own applicability table).
Shape common to both: one boolean gates every Kubernetes-API resource; the
Helm values become a local read by the release and by a sensitive output; the
release's preconditions get twins on the output; the operator owns the
Secrets; `moved` blocks make the new `count`s explicit; verification is a
mocked suite, an unconfigured-provider `plan`/`apply`, a live default-path
upgrade, and a live infrastructure-only deploy.

Azure #102 is the closer template for this module: like Azure, the module's
cloud-side ingress frontend (static IP, DNS) is independent of the
Kubernetes Ingress object.

### Chart baseline

Chart `2.0.0` is already the default and the floor here: #53 (merged,
`e39359b`) adopted it, `n8n_chart_version` now requires major 2 or higher,
and `helm_release.n8n` carries the same two preconditions as AWS and Azure
(worker pools need a chart that renders `queueMode.workerGroups`; an n8n
image tag reading below 3.0 is rejected). Chart 1.x is not supported, so the
values, the Secret names (`n8n-task-runner-token`), and the preconditions the
port mirrors are the chart-2.0.0 ones, as on the two siblings. An earlier
draft of this document assumed chart 1.16.0 from a stale checkout; that is
superseded. AWS's `awsRoleArn` removal is the one #217 detail that does not
apply (GKE uses a Workload Identity annotation, not a role ARN).

### Resource table

| Resource (file) | Today | Infrastructure-only |
|---|---|---|
| `module.controllers` KEDA release (`controllers.tf`) | `install_keda` | root passes `install_keda && create_kubernetes_resources` |
| `module.controllers` pd-balanced StorageClass | `create_pd_balanced_storage_class` | root passes `create_pd_balanced_storage_class && create_kubernetes_resources` |
| `kubernetes_namespace.n8n` (`n8n.tf`) | `create_namespace` | none |
| `kubernetes_service_account_v1.n8n` | `n8n_image_pull_secrets` non-empty | none (operator creates it; decision 4) |
| `kubernetes_secret.n8n`, `n8n_license`, `n8n_db`, `n8n_redis`, `n8n_redis_username`, `n8n_redis_tls`, `n8n_s3`, `kubernetes_secret_v1.n8n_ca_bundle` | per Secret-ref switches | none |
| `random_password.task_runner_token`, `kubernetes_secret_v1.n8n_task_runner_token` | always | none |
| `helm_release.n8n` | always | none |
| `kubernetes_pod_disruption_budget_v1` x2, `kubernetes_horizontal_pod_autoscaler_v2.n8n_webhook` (`scaling.tf`) | per toggles | none |
| `kubernetes_deployment_v1.redis_exporter`, `kubernetes_service_v1.redis_exporter` (`observability.tf`) | `redis_exporter_enabled` | none |
| `kubernetes_secret.redis_auth`, `terraform_data.redis_auth_gate`, `kubectl_manifest.redis_trigger_auth` (`keda.tf`) | per Redis/KEDA toggles | none |
| `kubectl_manifest.backendconfig`, `frontendconfig`, `managed_certificate` (`crds.tf`) | `create_ingress` (+ `tls_mode`) | none |
| `kubernetes_ingress_v1.n8n`, `time_sleep.wait_for_lb_cleanup` (`n8n.tf`) | `create_ingress` | none |
| `google_container_cluster`, node pool, Cloud SQL, Memorystore, GCS + HMAC key, KMS, `google_service_account.n8n`, `google_service_account_iam_member.n8n_workload_identity`, `google_project_iam_member.n8n_cloudsql_client` | as today | as today |
| `google_compute_global_address.lb`, `google_dns_record_set.n8n`, `google_compute_ssl_certificate.n8n`, `tls_*.self_signed`, `google_compute_security_policy.n8n` (`dns.tf`) | `create_ingress` (+ DNS/TLS inputs) | as today (decision 2) |

`examples/customer-managed-*`, `examples/split-ingress`, and
`examples/cloudflare` carry their own Kubernetes resources; they are
unaffected.

## Decisions

1. **One switch, `create_kubernetes_resources`, default `true`,
   `nullable = false`.** Same name as AWS and Azure. Overrides `install_keda`,
   `create_pd_balanced_storage_class`, `create_namespace`,
   `n8n_webhook_hpa_enabled`, the PDB toggles, `redis_exporter_enabled`, and
   the Secret-creating toggles. Terraform cannot tell a default `true` from an
   explicit one, so the override is silent, as on AWS and Azure; docs and the
   variable description say so. Any rule that requires a prerequisite
   attestation when `install_keda = false` is skipped in this mode.

2. **The static IP, Cloud DNS records, certificate material, and Cloud Armor
   policy stay module-owned.** Evidence from `dns.tf`:
   `google_compute_global_address.lb` is gated on `create_ingress` only;
   `google_dns_record_set.n8n` takes its `rrdatas` from that address, not from
   any Kubernetes object; `google_compute_ssl_certificate.n8n` and the
   self-signed material are Google/TLS-provider resources; the Cloud Armor
   policy is a Google resource that the *BackendConfig CR* only references by
   name (`crds.tf`). None reads Kubernetes state. This is the Azure situation
   (Application Gateway and DNS independent of the Ingress), not the AWS one
   (Route 53 alias and ALB lookup depend on a controller-created ALB). So
   they stay governed by `create_ingress` and the DNS/TLS inputs, and
   `create_ingress` is **not** overridden.
   Consequences:
   - `kubernetes.io/ingress.global-static-ip-name`, the pre-shared
     certificate name, and the Cloud Armor policy name must reach the operator
     through outputs (`static_ip` exists; add the address *name*, the
     pre-shared certificate name, and the effective Cloud Armor policy name).
   - `lb_ingress_ip` reads `kubernetes_ingress_v1.n8n[0].status`; it must
     return `null` (or the documented fallback string) when the resource has
     no instance, via `try`/`one`.
   - A `ManagedCertificate` only provisions once DNS resolves to the static
     IP. With `cloud_dns_zone_name` set the module keeps the A record, so that
     ordering works once the operator applies the CR; with external DNS the
     operator creates the A record first.

3. **Values in one local, released and exported unchanged.**
   `local.n8n_helm_values = yamlencode(merge({...}))` moves verbatim out of
   `helm_release.n8n.values`; the release becomes
   `count = create_kubernetes_resources ? 1 : 0` with
   `values = [local.n8n_helm_values]`. Output is `sensitive = true`. A
   plan-time assertion `local.n8n_helm_values == helm_release.n8n[0].values[0]`
   is required, **with a caveat specific to this module**: `AGENTS.md`
   records that `helm_release.values` is unknown at `command = plan` under the
   mock provider (the release depends on `kubernetes_namespace`), so Azure's
   in-suite byte-identity assertion may not be expressible here. Fallback: a
   plan test that the output is plan-known and decodes to the expected keys,
   plus the live byte-identity check (design "Verification"). Open question 1.

4. **ServiceAccount and Workload Identity.** The Google side of Workload
   Identity (`google_service_account.n8n` and the `workloadIdentityUser`
   binding) stays Terraform-owned and keeps following
   `local.n8n_service_account_name`, which is plan-known from inputs
   (`n8n_kube_svc_account`, plus `-pull` when `n8n_image_pull_secrets` is
   non-empty). The Helm values are unchanged, so the chart still creates the
   annotated account when there are no pull secrets
   (`serviceAccount.create = !n8n_manages_service_account`). When pull secrets
   are set, `kubernetes_service_account_v1.n8n` has no instance and the
   **operator creates** `<n8n_kube_svc_account>-pull` with the
   `iam.gke.io/gcp-service-account` annotation and the image pull secrets.
   New outputs: `n8n_service_account_name` (effective KSA name) and, reusing
   the existing `workload_identity_service_account`, the GSA email. Docs give
   the exact `kubectl` object. A wrong name silently falls back to the node's
   default identity (`docs/troubleshooting.md`), so the docs and the example
   README check this explicitly.

5. **Operator-owned Secrets; hard validation, not a warning.** The repo's
   convention for an ignored input is a non-failing `check`. For a credential
   the module cannot place anywhere, that is wrong: a literal would still be
   written to Terraform state while doing nothing. In this mode validation
   rejects non-null literals for the credentials the module would otherwise
   write into a Kubernetes Secret: `n8n_license_key`, `n8n_encryption_key`,
   and, only on the path that would copy them, `redis_password` (external
   Redis), the literal database password (external database) and
   `gcs_hmac_secret` (bring-your-own HMAC key). On the module-managed paths
   those inputs are ignored and not rejected. Existing
   `*_secret_ref` inputs (license, license cert, credentials overwrite,
   database password, Redis password) stay legal in both modes and change which
   Secret name appears in the values; this module already has more refs than
   Azure did, so no new ref inputs are added unless task 1 finds a literal
   with no ref (for example the OTLP headers or log-streaming destinations
   inputs, if they exist here). The module generates no task-runner token
   (the `n8n-task-runner-token` Secret, unconditional today, moves to the
   operator),
   and `n8n_encryption_key` output is `null` in the mode, as on AWS and Azure.
   The operator generates `N8N_ENCRYPTION_KEY`, stores it in the Secret the
   chart references (`n8n-enterprise-secrets`, or the one named by
   `existing_n8n_core_secret_name`), and keeps it stable across upgrades.
   `n8n_extra_ca_pem` stays legal (public certificate, hashed into a pod
   annotation); the operator creates `n8n-ca-bundle-secret`.

   Sensitive outputs the operator needs to create those Secrets already exist
   for the database password, HMAC access id, and HMAC secret
   (`n8n_database_password`, `gcs_hmac_access_id`, `gcs_hmac_secret`). Missing,
   to add: the Memorystore AUTH string (`redis_auth_string`) and the
   Memorystore server CA (`redis_server_ca_pem`). `n8n_database_password` is
   `null` with `postgres_password_write_only = true`; the docs state the
   operator must then create the Secret named by
   `n8n_database_password_secret_ref` with the same password as
   `postgres_password_wo`, or the DB secret reference resolves to nothing.

   `optional` on `secretKeyRef`s follows ownership as on Azure: refs to
   caller-owned Secrets are non-optional.

6. **CRD manifests as outputs.** Four CRD-backed objects have no operator
   equivalent without hand-copied YAML, and the chart's Services and
   `ScaledObject` reference them by name: `BackendConfig` (`n8n-backendconfig`,
   referenced from the Service annotation in the values),
   `FrontendConfig` (`n8n-frontendconfig`, referenced from the Ingress
   annotation), `ManagedCertificate` (`n8n-managed-cert`), and the KEDA
   `TriggerAuthentication` (`n8n-redis-auth`). Each `yamlencode` body becomes
   a local shared by the `kubectl_manifest` and a new output
   (`n8n_backendconfig_manifest`, `n8n_frontendconfig_manifest`,
   `n8n_managed_certificate_manifest`, `n8n_keda_trigger_authentication_manifest`).
   Not sensitive: they carry Secret names, not values. The exception is
   `n8n_keda_trigger_authentication_manifest`, which is `sensitive = true`
   because it derives from sensitive inputs. `managed_certificate`
   and the Cloud Armor attachment in the BackendConfig are `null`/omitted
   exactly when the managed resource would not exist. This is *telling*, not
   asking: it follows Azure decision 6 and avoids hand-copied YAML that can
   drift (Azure's cubic review flagged exactly that in its docs).
   The Ingress object itself is **not** an output; the docs derive its hosts
   and routes from the existing `n8n_ingress_hosts`,
   `n8n_main_route_prefixes`, `n8n_webhook_route_prefixes`,
   `n8n_main_service_name`, and `n8n_webhook_service_name` outputs, and say
   so explicitly rather than embedding path lists.

7. **Provider independence is a requirement, proven.** With every
   Kubernetes-API resource at `count = 0`, unconfigured `kubernetes`, `helm`,
   and `kubectl` providers must plan and apply cleanly. Existing references
   to `helm_release.n8n`, `kubernetes_namespace.n8n`,
   `kubernetes_ingress_v1.n8n`, and the Secrets (in `depends_on`, `outputs.tf`,
   `scaling.tf`) become `try(...[0], null)`/`one(...)` forms or move behind
   the same gate. `helm_release.n8n.name` in the PDB selectors (`n8n.tf`)
   becomes the constant `"n8n"` where the gated resource is itself gated.
   Output `n8n_helm_release_name`-style values keep a plan-known constant;
   release-attribute outputs become `null`.
   `modules/controllers` needs no new input: the root passes already-gated
   values, and the submodule's only resources are the KEDA namespace/release
   and the StorageClass, both of which then have `count = 0`.

8. **Explicit `moved` blocks.** Terraform infers the move for a resource that
   only gains a `count`; AWS and Azure add blocks anyway for explicitness.
   `refactoring.tf` gets blocks for each resource that gains a `count` and
   currently has an unconditional singleton address. From a read of
   `n8n.tf` at `db6fe51` that is `helm_release.n8n`,
   `random_password.task_runner_token`, and
   `kubernetes_secret_v1.n8n_task_runner_token` (the same three AWS moved,
   minus the `time_sleep` that already has a `count` here). Everything else
   (`kubernetes_secret.*`, namespace, PDBs, Ingress, `time_sleep`, KEDA
   `redis_*`) already carries a `count` and needs none; task 2 confirms. The
   `kubernetes_secret.n8n` count expression (`local.manage_core_secret`) and
   `random_id.n8n_encryption_key` also gain the term, directly in each
   resource's `count` (`&& var.create_kubernetes_resources`);
   `local.manage_core_secret` stays ownership-neutral. `AGENTS.md` and
   `CHANGELOG.md`
   must be checked for any "no `moved` blocks" statement and updated in the
   same change.

9. **Teardown order is a GKE-specific risk.** Today the module deletes the
   Ingress, then `time_sleep.wait_for_lb_cleanup` waits for the L7 load
   balancer, NEGs, and firewall rules to release, before the namespace, the
   static IP, the Cloud Armor policy, or the VPC go. In this mode the
   operator owns the Ingress, so Terraform cannot sequence it. The docs
   prescribe: delete the operator's Ingress and wait for the LB to disappear
   *before* `terraform destroy`, otherwise the static IP, the Cloud Armor
   policy, and the VPC/subnet destroy fail with "in use". The wait gate is
   removed in the mode (nothing to wait on). Must be proven live.

10. **`create_ingress` remains independent.** `create_kubernetes_resources =
    false` with `create_ingress = true` (default) yields the static IP, DNS
    record, certificate material and Cloud Armor policy, and *no* Ingress.
    `create_ingress = false` additionally drops those, as today. Both are
    legal combinations; the example uses the first.

## Risks

- **Toggling off on a live deployment is destructive**: Terraform uninstalls
  n8n and deletes the namespace and the Secrets it created. No migration
  path; docs say so and recommend the mode for new deployments only.
- **Twin preconditions can drift** (two rules). A comment on each side
  names the other; a test per side covers it.
- **Silent override** of several toggles (decision 1).
- **Values are a public contract by side effect.** The output description
  says its content follows `n8n_chart_version`.
- **GKE Ingress contract.** The operator's Ingress must keep the module's
  annotations (`kubernetes.io/ingress.class`, static IP name,
  `networking.gke.io/v1beta1.FrontendConfig`, managed-certificate or
  pre-shared-cert annotation) and route set. The example README derives them
  from outputs.
- **Teardown order** (decision 9).
- **Mock limits** (`AGENTS.md` "Known mock provider limitations"): the values
  string and anything depending on `kubernetes_namespace` is unknown at
  plan; assertions are at the output/variable contract level.
- **Chart 2.0.0 task-runner token.** The token Secret is unconditional today
  and the chart reads it only through `taskRunners.authToken.existingSecret`;
  in the mode the operator must create `n8n-task-runner-token` (key
  `N8N_RUNNERS_AUTH_TOKEN`) with the same name the values reference.

## Verification

Same four layers as AWS and Azure, with the GKE caveats noted:

1. Mocked: new `tests/infrastructure-only.tftest.hcl` (root), plus
   `examples/infrastructure-only/tests/defaults.tftest.hcl`; the default-path
   suite must stay green on Terraform 1.16.6 and the 1.13.0 floor.
2. Provider-less: isolated configuration at the locked `kubernetes`, `helm`,
   `kubectl`, `time` versions with no provider block and no kubeconfig, one
   resource of each type at `count = 0`: `terraform init`, `plan`, `apply`
   exit 0. This repo's `examples/small/providers.tf` and the mocks all
   configure the `kubectl` provider, so the proof must show the *module*
   needs none.
3. Live default-path upgrade on `examples/small` from `main`: plan is only the
   `moved` blocks (0/0/0), no pod/Secret/Helm revision drift, byte-identical
   `n8n_helm_values` against `helm get values`.
4. Live infrastructure-only deploy: apply with no Kubernetes provider, follow
   the example README (controllers, Secrets, ServiceAccount, CRs from the
   manifest outputs, n8n from the values output, Ingress), smoke test, then the
   documented teardown order and `terraform destroy` with no orphans.
   Operator rules: use the operator's own project, region and permanent Cloud
   DNS zone, a generic FQDN and the team's standard labels.

## Applicability against AWS #217 and Azure #102

| Item | AWS #217 | Azure #102 | GKE |
|---|---|---|---|
| `create_kubernetes_resources` switch | yes | yes | Port |
| Values local + `n8n_helm_values` / chart repository / version outputs | yes | yes | Port |
| Twin preconditions on the output | two | two | Two (worker-pools chart support, n8n 3.x image), same as both siblings |
| Reject literal license/encryption key | yes | yes, plus Blob, OTLP, log streaming | Port; list fixed in task 1 |
| License input in the mode | none required, at most one ref (falls back to the core Secret) | none required, at most one ref (falls back to `n8n-license-secret`) | Port, Azure's fallback (`n8n-license-secret` / `license-key`, the name the direct-key path already uses) |
| New `*_secret_ref` inputs | no | two | None expected; existing refs already cover credentials (verify) |
| `moved` blocks | 4 | 6 | Three expected (`helm_release.n8n`, `random_password.task_runner_token`, `kubernetes_secret_v1.n8n_task_runner_token`); confirmed in task 2 |
| `modules/controllers` input | added (controllers + StorageClass) | not needed | Not needed (root passes gated values) |
| Controllers/StorageClass gating | LBC, CA, metrics-server, KEDA, gp3 | KEDA | KEDA, pd-balanced StorageClass |
| Cloud ingress frontend and DNS skipped | yes (Route 53, ALB lookup) | no (gateway, DNS kept) | No: static IP, DNS, cert, Cloud Armor kept (decision 2) |
| CRD manifests as outputs | no | `TriggerAuthentication`, AGIC rewrite | `BackendConfig`, `FrontendConfig`, `ManagedCertificate`, `TriggerAuthentication` |
| Operator-built Ingress | from outputs | from outputs | From outputs (decision 6) |
| ServiceAccount handling | operator, via Pod Identity names | operator | Operator; WI binding stays (decision 4) |
| EKS access entries / Azure RBAC | documented gap | documented gap | GKE: the operator needs cluster access, for example `roles/container.developer` or another IAM path plus an appropriate Kubernetes RBAC binding; documented, not implemented |
| Smoke-test option | `SMOKE_SKIP_STORAGECLASS` | `SMOKE_SKIP_OPERATOR_INSTALLED_CONTROLLERS` | One option covering no module-installed KEDA, Ingress, StorageClass |
| Example | `examples/infrastructure-only` | same | Same, small sizing; Memorystore AUTH/TLS off by default, enabled through the module inputs |
| Teardown ordering | n/a | n/a | New: LB must be gone before destroy (decision 9) |
| Chart baseline | 2.0.0 | 2.0.0 | 2.0.0 (adopted in #53, merged) |

## Open questions

1. Does the mocked `command = plan` expose `helm_release.n8n[0].values[0]`
   well enough to assert byte-identity in-suite, given the known unknown-at-
   plan limitation? If not, rely on the live check only.

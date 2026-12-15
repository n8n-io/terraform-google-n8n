# Troubleshooting

Issues observed in real deployments and how to resolve them. If you hit something not covered here, open an issue.

Upgrading from an earlier interface (topology transitions, newly reserved
environment variables, corrected URLs, Redis prefix changes)? See
[`docs/upgrading-n8n.md`](./upgrading-n8n.md) first.

## `terraform apply`: `no cached repo found ... hashicorp-index.yaml`

**Symptom**

One or more `helm_release` resources fail at create time with:

```
Error: could not download chart: no cached repo found.
(try 'helm repo update'):
open /Users/<you>/Library/Caches/helm/repository/<repo>-index.yaml: no such file or directory
```

**Cause**

The `hashicorp/helm` Terraform provider embeds the Helm SDK v3 and reuses the local Helm CLI's repository cache (`$HELM_REPOSITORY_CACHE`). This is still true on the `~> 3.0` provider line this module pins: provider 3.x is a Plugin Framework rewrite, but it continues to vendor `helm.sh/helm/v3`, so the embedded SDK is unchanged from the 2.x era. When the system Helm CLI is **Helm 4** (released 2025), the cache layout differs slightly from the v3 SDK's expectations and the SDK fails to find the index files even though the chart URL is hard-coded in the `helm_release` block.

This is environmental, not a module bug, but anyone running Helm 4 on macOS will see it. (Note: if the repository cache is already populated, for example from earlier `helm repo add`/`helm repo update` runs, the apply succeeds without intervention; the failure only appears against an empty or Helm-4-only cache.)

**Fix**

Pre-populate the v3-compatible cache once before the first apply:

```bash
helm repo add kedacore https://kedacore.github.io/charts
helm repo update
```

Then re-run `terraform apply`. Already-created resources are skipped; only the failed `helm_release`s are retried.

If your environment supports it, downgrading to Helm 3 also resolves the issue:

```bash
brew uninstall helm
brew install helm@3
```

## `ManagedCertificate` stuck in `Provisioning`

**Symptom**

With `tls_mode = "google_managed"` (the default), `kubectl get managedcertificate -n <n8n_kube_namespace>` shows `Provisioning` well past the few minutes it normally takes, and HTTPS to `n8n_fqdn` fails or falls back to a default/self-signed certificate.

**Cause**

Google's `ManagedCertificate` controller only issues a certificate once the domain in `spec.domains` (the module's `n8n_fqdn`) resolves, via DNS, to the load balancer's `static_ip`. If the A-record does not exist yet, points at the wrong IP, or has not propagated, the certificate sits in `Provisioning` indefinitely, there is no timeout or error surfaced beyond `kubectl describe managedcertificate`.

This most often happens when `cloud_dns_zone_name` is left empty (the module does not manage DNS) and the operator has not yet created the A-record at their own DNS provider, or when a stale record from a previous deployment still points at a different IP.

**Fix**

1. Confirm the static IP: `terraform output -raw static_ip`.
2. Confirm DNS resolves to it: `dig +short n8n.yourdomain.com`.
3. If it doesn't, create or correct the A-record (see [`post-deployment.md`](./post-deployment.md)).
4. Re-check status: `kubectl describe managedcertificate -n <n8n_kube_namespace>`. The `status.domainStatus` field lists a per-domain state (`FailedNotVisible` means DNS still doesn't resolve to the LB from Google's perspective).

Once DNS is correct, provisioning typically completes within a few minutes; no `terraform apply` is needed, the controller reconciles on its own.

## Smoke test reports `HTTP 000` after a recent destroy + re-apply

**Symptom**

`tests/scripts/smoke-test.sh` fails the HTTP health, redirect, and API checks with `HTTP 000` against the n8n URL. Direct `dig n8n.example.com` resolves correctly, but `curl https://n8n.example.com/healthz` exits with code 6 (`CURLE_COULDNT_RESOLVE_HOST`).

**Cause (macOS)**

`mDNSResponder` cached the NXDOMAIN response from the previous deployment's destroy phase and is serving it for 5-15 minutes even after Terraform re-created the DNS A-record. `dig` and `host` bypass `mDNSResponder`; `curl`, browsers, and anything else using `getaddrinfo()` do not.

This only reproduces when the same FQDN is reused across consecutive `apply` -> `destroy` -> `apply` cycles on the same workstation, which is common during iterative development of this module but unusual in production.

**Fix**

Flush the macOS DNS cache:

```bash
sudo killall -HUP mDNSResponder
```

Or wait for the negative cache to age out (typically 5-15 minutes). To avoid the issue entirely, use a fresh subdomain per deployment.

## Workload Identity: pods can't reach Cloud SQL or GCS

**Symptom**

n8n pods crash-loop or log permission-denied errors calling Cloud SQL or GCS, even though `google_project_iam_member.n8n_cloudsql_client` and the storage bucket IAM binding exist in state.

**Cause**

Workload Identity binds a Kubernetes ServiceAccount (KSA) to a Google service account (GSA) via an annotation plus an IAM policy binding (`google_service_account_iam_member.n8n_workload_identity`), not via a mounted key file. If the n8n Helm chart's `serviceAccount.name` does not match `n8n_kube_svc_account`, or the pod was scheduled before the KSA annotation propagated, the pod authenticates as the GKE node's default identity instead of the intended GSA and every Google API call is denied.

**Fix**

1. Confirm the KSA is annotated: `kubectl get serviceaccount <n8n_kube_svc_account> -n <n8n_kube_namespace> -o yaml` should show `iam.gke.io/gcp-service-account: <workload_identity_service_account output>`.
2. Confirm the pod actually uses that KSA: `kubectl get pod <pod> -n <n8n_kube_namespace> -o jsonpath='{.spec.serviceAccountName}'`.
3. If either is wrong, restart the affected pods after fixing the mismatch (a fresh pod picks up the metadata server token immediately; existing pods do not refresh mid-flight).

## `terraform destroy` hangs on namespace, finalizers, or PSA peering

See [destroy-cleanup.md](./destroy-cleanup.md).

## `gke_enable_private_endpoint = true`: provider/kubectl unreachable

**Symptom**

After enabling `gke_enable_private_endpoint`, `terraform apply` (or a
standalone `kubectl`/`helm`) hangs or times out connecting to the cluster,
even though the plan itself succeeded and the GKE cluster shows healthy in
the Cloud Console.

**Cause**

The GKE control plane no longer accepts client traffic on its public
endpoint in this mode (`private_cluster_config.enable_private_endpoint`).
Only a host with network connectivity to the VPC the cluster's subnet lives
in, directly, peered, or via Cloud VPN/Interconnect, can reach it, and only
from the same region as `gcp_region` unless the cluster's
`master_global_access_config` is enabled out of band (this module leaves it
at the provider default, disabled). A laptop or CI runner on the public
internet or in a different region's network cannot reach it at all.

**Fix**

1. Confirm `terraform output -raw gke_cluster_endpoint` is an internal
   (RFC 1918) address, not a public IP.
2. Check whether the apply host's source CIDR is one of the entries in
   `gke_control_plane_authorized_networks` (`gcloud container clusters
   describe <cluster> --region <gcp_region>
   --format='value(masterAuthorizedNetworksConfig)'`). Whether GKE also
   filters private-endpoint traffic by this list depends on the cluster's
   `privateEndpointEnforcementEnabled` setting, which this module does not
   set, so list the apply host's network to be safe.
3. Run `terraform apply`/`kubectl`/`helm` from a host with that connectivity:
   a bastion VM inside the VPC, a host on a peered/VPN-connected network, or
   a Cloud Build private pool with verified routing to the control plane
   (VPC peering alone is not transitive).
4. If the apply host is in a different region than `gcp_region`, either move
   it into the same region or fork `gke.tf` to add a
   `master_global_access_config { enabled = true }` block.
5. If the failure happened during the apply that first enabled the private
   endpoint, the providers were still using the old public address. Re-run
   the apply from a host with private connectivity. See
   [Switching an existing deployment to the private endpoint](./post-deployment.md#switching-an-existing-deployment-to-the-private-endpoint).
6. For `kubectl`, re-run the `kubectl_config_command` output, which adds
   `--internal-ip` in this mode.

## Existing GKE cluster: provider fails before the first plan

**Symptom**

With `create_gke = false`, `terraform plan` fails immediately on the
`kubernetes`/`helm`/`kubectl` provider blocks (connection refused, `no such
host`, or a 401/403 from the Kubernetes API), before any resource is even
evaluated.

**Cause**

These providers need a real cluster endpoint and CA certificate at
configuration time. When the module creates the cluster
(`create_gke = true`), the standard examples defer that configuration behind
a `data.google_container_cluster` or the module's own outputs, which only
resolve after the cluster exists. Against an existing cluster, your root must
supply working credentials and the correct endpoint from the very first plan,
typically via `data.google_client_config` and
`data.google_container_cluster.existing` in your own `providers.tf` (see
[`examples/customer-managed-cluster/providers.tf`](../examples/customer-managed-cluster/providers.tf)).

**Fix**

1. Confirm your active identity can read the cluster:
   `gcloud container clusters describe <existing_gke_cluster_name> --region <gcp_region>`.
2. Confirm the provider blocks reference `data.google_container_cluster.existing`
   (or the module's `gke_cluster_endpoint`/`gke_cluster_ca_certificate` outputs
   from a separate, already-applied root), not a hard-coded or stale endpoint.
3. Re-run `gcloud auth application-default login` if credentials expired.

## Existing GKE cluster: Workload Identity propagation lag

**Symptom**

n8n pods on an existing cluster crash-loop with Google API permission errors
immediately after the first apply, but the same configuration works fine on a
subsequent `apply` with no changes.

**Cause**

The IAM policy binding
(`google_service_account_iam_member.n8n_workload_identity`) that lets the
Kubernetes ServiceAccount impersonate the Google service account can take up
to a couple of minutes to propagate through Google's IAM backend, longer than
a module-managed cluster's own node-pool provisioning time usually leaves to
absorb. On a pre-existing cluster the n8n pods can schedule and start well
before that binding is visible.

**Fix**

Restart the affected pods once the binding has had time to propagate:

```bash
kubectl -n <n8n_kube_namespace> rollout restart deployment
```

See also
[Workload Identity: pods can't reach Cloud SQL or GCS](#workload-identity-pods-cant-reach-cloud-sql-or-gcs)
above for the general annotation/ServiceAccount-mismatch case.

## Seeing and delaying an upcoming GKE upgrade

**Symptom**

A node-pool or control-plane upgrade lands during business hours: node
upgrades surge and drain pods, which restarts n8n's main, worker, and
webhook-processor pods.

**Cause**

`gke_release_channel` (default `STABLE`) puts the cluster on Google's own
upgrade cadence for that channel. GKE schedules non-emergency maintenance
whenever it likes unless you tell it otherwise, and once a Kubernetes
minor's support window ends GKE force-upgrades nodes regardless of channel
or any auto-upgrade setting.

**See it coming**

- `gcloud container clusters describe <cluster> --region=<gcp_region> --format='value(currentMasterVersion,releaseChannel.channel)'`
  shows the current control-plane version and channel.
- `gcloud container get-server-config --region=<gcp_region> --format='yaml(channels)'`
  lists each channel's currently offered version range, so you can see
  whether the cluster's minor is near a channel's upper bound.
- GKE writes
  [cluster notifications](https://cloud.google.com/kubernetes-engine/docs/concepts/cluster-notifications)
  to Cloud Logging. Filter on
  `jsonPayload.@type="type.googleapis.com/google.container.v1beta1.UpgradeAvailableEvent"`
  to see when a new version becomes available on the cluster's channel. This
  is notice that a version exists, not the time GKE will upgrade this
  cluster. `UpgradeEvent` is sent only when an upgrade starts.
- The
  [release schedule](https://cloud.google.com/kubernetes-engine/docs/release-schedule)
  shows each channel's planned availability and end-of-support dates for a
  given minor.

**Fix**

Set `gke_maintenance_recurring_window` to confine non-emergency maintenance
to a window you choose (e.g. a weekly low-traffic slot). A recurring window
is required before you can add an entry to `gke_maintenance_exclusions` to
hold maintenance off entirely across a specific period (a release, a
freeze, a migration). A `scope = "NO_MINOR_UPGRADES"` or
`"NO_MINOR_OR_NODE_UPGRADES"` exclusion also holds the cluster's Kubernetes
minor in place without pinning `gke_min_master_version`. Both are ignored
when `create_gke = false`; configure maintenance on the existing cluster
out of band instead.

Timestamps must be UTC and end in `Z`, and each `end_time` must be after
its `start_time`. GKE allows at most 20 exclusions per cluster, at most 3 of
them with scope `"NO_UPGRADES"` (the default when `scope` is omitted), and
each `"NO_UPGRADES"` exclusion may last at most 90 days. The module checks
these limits at plan time.

**Removing exclusions:** set `gke_maintenance_exclusions = []` while
`gke_maintenance_recurring_window` is still set, apply, and confirm GKE no
longer lists them (`gcloud container clusters describe <cluster>
--region=<gcp_region> --format='yaml(maintenancePolicy)'`). Only then clear
the window. If you clear both in the same apply, the module drops the whole
`maintenance_policy` block, and the google provider then sends the
cluster's existing exclusions back to GKE, so they stay in force until
their `end_time`.

Terraform cannot see an exclusion left behind this way: the next
`terraform plan` shows `No changes`, because the module no longer manages a
`maintenance_policy` block. Only the `gcloud ... --format='yaml(maintenancePolicy)'`
command above shows it. To remove it, set `gke_maintenance_recurring_window`
again with `gke_maintenance_exclusions = []`, apply, confirm `gcloud` lists
no exclusions, then set the window back to `null` and apply.

Live check (2026-12-14, `examples/small`, module-managed cluster on
`1.36.6-gke.1146000`): clearing both inputs in one apply left a
`NO_MINOR_UPGRADES` exclusion on the cluster while the next plan showed
`No changes`. Setting the window again with `gke_maintenance_exclusions =
[]` removed the exclusion, and clearing the window afterwards left GKE
with an empty maintenance policy and a clean plan.

**Limit:** once a minor's standard support (or, on the `EXTENDED` channel,
extended support) ends, the upgrade becomes mandatory: GKE force-upgrades
nodes regardless of any exclusion. On `EXTENDED`, GKE also starts moving
clusters to the next minor about 2 months before extended support ends,
unless a `"NO_MINOR_UPGRADES"` or `"NO_MINOR_OR_NODE_UPGRADES"` exclusion
holds the minor until the end date. A `"NO_UPGRADES"` exclusion active at
that point can defer the forced upgrade by at most 90 days, not
indefinitely. Plan a deliberate chart/version requalification before that
window runs out rather than relying on the exclusion alone.

## Switching `gke_release_channel` to a slower channel on an existing cluster

**Symptom**

You change `gke_release_channel` (e.g. from `REGULAR` to `STABLE`, this
module's default since the breaking change in CHANGELOG.md) on a cluster
already running a Kubernetes minor the new channel does not currently offer.

**Cause / expected behavior**

Per Google's documentation on
[release channels](https://cloud.google.com/kubernetes-engine/docs/concepts/release-channels),
moving to a slower channel is not a downgrade: GKE does not roll the
control plane or nodes back to a version the new channel offers. Per
[Google's guide to changing a cluster's release channel](https://cloud.google.com/kubernetes-engine/docs/how-to/release-channels),
the switch is allowed when the control plane's *minor* version is available
in the target channel. If the minor is not available there, GKE rejects the
channel change.

Live check (2026-12-08, `us-east4`, module-managed cluster on
`1.36.4-gke.2377003`): the `STABLE` channel's valid versions at that moment
listed `1.36.4-gke.2046004` but not `1.36.4-gke.2377003` (and its default was
`1.35.8`), so the cluster's exact version was not offered on `STABLE`.
Switching `REGULAR` to `STABLE` was still accepted by the GKE API as an
in-place change, left the control plane and node versions unchanged, and the
next plan showed no changes. That is the same minor with a newer patch than
the target channel offered, which matches Google's minor-version rule. A
cluster on a whole minor the slower channel does not offer at all was not
exercised; for that case treat the paragraph above as Google's documented
behavior, not something this module's tests prove.

**Fix**

Before switching to a slower channel, compare the `MAJOR.MINOR` part of the
cluster's current control-plane version (`gcloud container clusters
describe <cluster> --region=<gcp_region>
--format='value(currentMasterVersion)'`) with the minors the target channel
offers (`gcloud container get-server-config`, above). The exact patch does
not need to be listed.

- If the target channel offers the current minor, apply the channel change.
  It does not change the cluster's version.
- If it does not, GKE rejects the change. Add a
  `gke_maintenance_exclusions` entry with `scope = "NO_MINOR_UPGRADES"`
  (set `gke_maintenance_recurring_window` too, since exclusions require
  one) so the current channel does not move the cluster to a newer minor, wait
  until the target channel offers the cluster's minor, then switch. The
  exclusion only holds until its `end_time`, so set an `end_time` that
  covers the whole wait: once it passes, GKE can move the cluster to a
  newer minor again. A `NO_MINOR_UPGRADES` exclusion cannot extend past
  the end of support for the cluster's minor.
  Alternatively, keep the previous channel for now (for example
  `gke_release_channel = "REGULAR"`).

## Referenced Secret errors (PostgreSQL, Redis, GCS HMAC, license, core, credential overwrites)

**Symptom**

The n8n Helm release fails at install/upgrade with a Kubernetes error like
`secret "<name>" not found`, or n8n pods start but immediately fail to
authenticate to the database, Redis, or GCS. For
`n8n_credentials_overwrite_secret_ref` specifically, pods instead fail to
*schedule* at all: `kubectl describe pod` shows `MountVolume.SetUp failed for
volume "credentials-overwrite"` with either `secret "<name>" not found` (the
Secret itself is missing) or `references non-existent secret key` (the
Secret exists but not the referenced `key`), because mounting a single Secret
key as a file is a kubelet-level operation that happens before the n8n
process ever starts. For `n8n_license_cert_secret_ref`, which reaches the
pods as an environment variable `secretKeyRef`, a missing Secret or key
leaves the pods in `CreateContainerConfigError` instead.

**Cause**

A `*_secret_ref` input (`n8n_database_password_secret_ref`,
`redis_password_secret_ref`, `n8n_license_key_secret_ref`,
`n8n_license_cert_secret_ref`, `existing_n8n_core_secret_name`, `gcs_hmac_secret_name`,
`n8n_credentials_overwrite_secret_ref`) only passes a *reference* through to
the chart; the module never creates, reads, or validates the referenced
Secret's existence or contents. A typo in the name, a wrong key inside the
Secret, or a Secret created in the wrong namespace all surface only once
Kubernetes resolves the reference while creating the pod's containers, either
by mounting the Secret as a volume or by reading it into an environment
variable through a `secretKeyRef`.

**Fix**

1. Confirm the Secret exists in the effective namespace:
   `kubectl get secret <name> -n <n8n_kube_namespace>`.
2. Confirm the key matches what you referenced (default `password` for
   database/Redis, `license-key` for the license key, `cert` for the offline
   license certificate, `accessSecret` for GCS
   HMAC; there is no default key for `n8n_credentials_overwrite_secret_ref`,
   both `name` and `key` are required):
   `kubectl get secret <name> -n <n8n_kube_namespace> -o jsonpath='{.data}'`.
3. Re-create the Secret with the correct name/key, then re-run
   `terraform apply` (Helm re-reconciles the release; Terraform itself holds
   no state for a Secret it never created).

## Credential-overwrite Secret content changes need a manual restart

**Symptom**

You updated the contents of the Secret referenced by
`n8n_credentials_overwrite_secret_ref` (e.g. rotated a prefilled OAuth
client secret), but n8n keeps using the old overwrite values.

**Cause**

The module mounts the selected key read-only at
`/etc/n8n/credentials-overwrite/overwrites.json` on every n8n role and sets
`CREDENTIALS_OVERWRITE_DATA_FILE` to that path; it never reads, hashes, or
copies the Secret's contents, so there is nothing for Terraform or the chart
to diff and no automatic Secret-hash-triggered rollout happens when only the
Secret's data changes (unlike a `terraform apply` that changes the Secret
*reference* itself, which does trigger a Helm upgrade). n8n also only reads
`CREDENTIALS_OVERWRITE_DATA_FILE` at process startup, so an already-running
pod keeps its old in-memory overwrites even after the mounted file's
contents update via kubelet's periodic Secret sync.

**Fix**

After changing the Secret's data (not its name/key reference), manually
restart all three n8n deployments so every pod re-reads the file on startup:

```bash
kubectl -n <n8n_kube_namespace> rollout restart deployment n8n-main n8n-worker n8n-webhook-processor
```

## Task-runner custom launcher configuration needs a matching image and a manual restart

**Symptom**

You set `n8n_task_runner_custom_config` to allowlist an additional package for
the Code node, but the task runner still rejects the package, ignores your
changes, or the sidecar container fails to start with a config-parsing error.

**Cause**

`n8n_task_runner_custom_config` only passes a ConfigMap name/key reference to
the chart's `taskRunners.customConfig`; the module never reads, validates, or
merges the referenced file's contents. Two behaviors follow directly from
that:

- **Whole-file replacement, not a merge.** The mounted file entirely replaces
  the task runner launcher's built-in configuration; it is not layered on top
  of, or merged with, the image's default allowlist. A config that omits the
  packages the built-in default normally allows loses access to those
  packages too.
- **Image-version alignment.** The launcher configuration file's schema and
  supported keys are defined by the exact task-runner image in use
  (`n8n_task_runner_image_tag`, or the n8n application image's tag when that
  is left null). A config written for one runner version can fail to parse,
  or silently ignore fields, on a different version.
- **No automatic rollout on content changes**, for the same reason as
  `n8n_credentials_overwrite_secret_ref` above: the module never reads the
  ConfigMap's data, so a `terraform apply` that only changes the ConfigMap's
  contents (not the `n8n_task_runner_custom_config` reference itself) gives
  Terraform and the chart nothing to diff.

**Fix**

1. Confirm the ConfigMap's contents match the schema the running task-runner
   image expects; check the image's own release notes for the version named
   by `n8n_task_runner_image_tag` (or the n8n application image tag).
2. After changing the ConfigMap's data, manually restart the two deployments
   that run the task-runner sidecar so every pod re-reads the file on
   startup:

   ```bash
   kubectl -n <n8n_kube_namespace> rollout restart deployment n8n-main n8n-worker
   ```

## Disruptive Redis transitions (prefix change, ownership switch)

See
[Disruptive Redis transitions](./customer-managed-infrastructure.md#disruptive-redis-transitions)
in the customer-managed infrastructure guide: changing `redis_key_prefix`, or
flipping `create_redis_instance`, on a deployment with in-flight or queued
jobs strands them under the old prefix or endpoint. Drain the queue first.

## KEDA finalizers block namespace or ScaledObject teardown

**Symptom**

`terraform destroy` (or a plain `kubectl delete namespace`) hangs with
`ScaledObject`/`TriggerAuthentication` custom resources stuck `Terminating`.

**Cause**

KEDA's admission webhook and operator attach finalizers to these custom
resources. If the KEDA operator (module-installed or
`existing_keda_prerequisites_attestation`-supplied) is already uninstalled,
or its webhook is unreachable, the finalizer never clears on its own.

**Fix**

See
[Namespace stuck in Terminating](./destroy-cleanup.md#namespace-stuck-in-terminating)
for the finalizer-stripping loop; run it before KEDA itself is removed
whenever possible, stripping finalizers after KEDA is already gone is the
fallback, not the first choice.

## Cloud KMS: managed resource fails to create with a permission error

**Symptom**

`google_sql_database_instance.n8n`, `google_redis_instance.n8n`,
`google_storage_bucket.n8n`, or `google_container_cluster.n8n` fails to
create/update with a permission-denied error referencing the Cloud KMS key.

**Cause**

A module-created CMEK key (`create_postgres_kms_key`/`create_redis_kms_key`/
`create_gcs_kms_key`/`create_gke_kms_key`) automatically grants the correct
service agent `roles/cloudkms.cryptoKeyEncrypterDecrypter`. A supplied
*existing* key (`existing_postgres_kms_key_id`/`existing_redis_kms_key_id`/
`existing_gcs_kms_key_id`/`existing_gke_kms_key_id`) gets no IAM from the
module by design, see
[Cloud KMS permissions](./customer-managed-infrastructure.md#cloud-kms-permissions).

**Fix**

Grant the relevant service agent the encrypter/decrypter role on the
existing key out of band, then re-run `terraform apply`:

```bash
# Cloud SQL
gcloud kms keys add-iam-policy-binding <key> --keyring <ring> --location <loc> \
  --member="serviceAccount:service-<project_number>@gcp-sa-cloud-sql.iam.gserviceaccount.com" \
  --role=roles/cloudkms.cryptoKeyEncrypterDecrypter

# Memorystore
gcloud kms keys add-iam-policy-binding <key> --keyring <ring> --location <loc> \
  --member="serviceAccount:service-<project_number>@cloud-redis.iam.gserviceaccount.com" \
  --role=roles/cloudkms.cryptoKeyEncrypterDecrypter

# GCS
gcloud kms keys add-iam-policy-binding <key> --keyring <ring> --location <loc> \
  --member="serviceAccount:service-<project_number>@gs-project-accounts.iam.gserviceaccount.com" \
  --role=roles/cloudkms.cryptoKeyEncrypterDecrypter

# GKE
gcloud kms keys add-iam-policy-binding <key> --keyring <ring> --location <loc> \
  --member="serviceAccount:service-<project_number>@container-engine-robot.iam.gserviceaccount.com" \
  --role=roles/cloudkms.cryptoKeyEncrypterDecrypter
```

## Customer-managed ingress: webhook traffic hits the wrong service

**Symptom**

Webhook, form, or MCP calls never start a workflow, while the editor works.
A `POST` returns `404`. A `GET` from a browser returns the editor page with
a `200` instead of the expected response. Slack or Telegram approval buttons
from a "Send and wait for response" node never resume the execution.

**Cause**

The request reached the main pods instead of the webhook processors. The
module runs n8n with production webhooks disabled on the main pods, so they
have no handler for these paths. A hand-built ingress
(`create_ingress = false`) routed one or more of
`n8n_webhook_route_prefixes` (`/webhook`, `/webhook-waiting`, `/form`,
`/form-waiting`, `/mcp`, `/webhook-waiting-slack`, `/webhook-waiting-telegram`)
to `n8n_main_service_name` instead of `n8n_webhook_service_name`, or its
catch-all rule matched first, see
[Ingress route ownership](./customer-managed-infrastructure.md#ingress-route-ownership).

For the Slack and Telegram callbacks only, the module-managed Ingress has the
same cause on module versions up to and including 0.2.0. It did not route
`/webhook-waiting-slack` or `/webhook-waiting-telegram`: they are separate
paths that the `/webhook-waiting` prefix does not match. Use a module
version later than 0.2.0, which routes both paths.

**Fix**

Update the ingress rules so every prefix in `n8n_webhook_route_prefixes`
targets `n8n_webhook_service_name`, declared before any catch-all rule, and
every other path targets `n8n_main_service_name`, both on
`n8n_service_port`. Iterate the output rather than hardcoding the prefixes,
so new entries reach your ingress on the next apply. The output assumes
n8n's default endpoint names. If you override `N8N_ENDPOINT_WEBHOOK_WAIT`
or a related endpoint variable through `n8n_extra_env`, add the matching
paths yourself, including the Slack and Telegram callbacks (the waiting
endpoint followed by `-slack` or `-telegram`).

## Customer-managed resource teardown: destroy touches something you own

**Symptom**

A `terraform plan -destroy` (or an actual `destroy`) on a mixed-ownership
deployment shows a change to a resource you expected to be entirely
customer-managed (an existing network, cluster, database, Redis instance,
bucket, namespace, or KMS key).

**Cause**

This should never happen: every customer-managed layer uses `count = 0` /
`for_each = {}` for the resources it would otherwise create. A change here
usually means a variable was left at its module-managed default (e.g.
`create_gke` accidentally left `true`) rather than explicitly set to `false`.

**Fix**

Re-check every ownership switch in your `terraform.tfvars` against the
[ownership matrix](./customer-managed-infrastructure.md#ownership-matrix), and
run `terraform plan -destroy` again before confirming a real destroy. Do not
proceed with a destroy that would touch a resource you did not expect
Terraform to manage.

## n8n logs `Postgres 16 is outside the supported range`

**Symptom**

Every n8n pod logs, at startup:

```text
Postgres 16 is outside the supported range and receives compatibility support only. Upgrade to Postgres 17 or newer.
```

**Cause**

n8n 3.x (the default since chart `2.0.0`) supports PostgreSQL 17 and newer. The database still runs PostgreSQL 16, either because the deployment explicitly pins `postgres_version = "POSTGRES_16"`, or because an external database (`create_postgres_instance = false`) runs 16. n8n keeps working; the warning is advisory. n8n checks the version only at startup, so after an upgrade to 17 or newer, the line stays in the logs of pods that started before the upgrade until they restart.

**Fix**

Upgrade the database to 17 or newer. For a module-managed instance, raise `postgres_version` after reading [Moving to the PostgreSQL 18 default](./upgrading-n8n.md#moving-to-the-postgresql-18-default): Cloud SQL runs an in-place major version upgrade with downtime and has no in-place downgrade. For an external database, upgrade it with your own tooling.

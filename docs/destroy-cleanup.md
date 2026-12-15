# Destroy & cleanup guide

This guide covers how to cleanly tear down the n8n infrastructure and troubleshoot the issues that most commonly arise during `terraform destroy` on Google Cloud.

## Customer-managed layers

On a mixed-ownership deployment (any `create_*` switch set to `false`), Terraform never destroys the resource you own: an existing network, GKE cluster, PostgreSQL database, Redis instance, GCS bucket, namespace, KEDA installation, or Cloud KMS key. Run `terraform plan -destroy` first and confirm it lists only module-owned resources before proceeding; see [`customer-managed-infrastructure.md`](./customer-managed-infrastructure.md#customer-managed-resource-teardown-boundary) for the full contract.

## Prerequisites

Before destroying, back up the following from `terraform output`:

```bash
terraform output -raw n8n_encryption_key     # Save to a password manager
terraform output -raw n8n_database_password  # Save to a password manager
```

`n8n_encryption_key` reflects whichever value is effective, whether the
module generated it or you supplied it directly via `n8n_encryption_key`; see
[`docs/upgrading-n8n.md`](./upgrading-n8n.md#exact-key-encryption-recovery) for
reusing a saved key on a restore or clone.

Set shell variables used throughout this guide:

```bash
PROJECT=$(gcloud config get-value project)
CLUSTER=$(terraform output -raw gke_cluster_name)
REGION=$(terraform output -raw gcp_region 2>/dev/null || echo us-east4)
NS=$(terraform output -raw n8n_kube_namespace)
```

## Deletion protection

Cloud SQL and the GKE cluster ship with deletion protection on by default, and the provider reads that flag from the live resource, not from a var passed only to `destroy`. So flip the flags with an `apply` first, then destroy:

```bash
terraform apply -auto-approve \
  -var gke_deletion_protection=false \
  -var postgres_deletion_protection=false \
  -var gcs_force_destroy=true
```

If that apply updated `kubernetes_ingress_v1.n8n` (for example the first apply after an upgrade that changed its timeouts), confirm GKE's finalizer is back on the Ingress before you destroy; see [Ingress still exists](#ingress-still-exists). Then destroy:

```bash
terraform destroy -auto-approve \
  -var gke_deletion_protection=false \
  -var postgres_deletion_protection=false \
  -var gcs_force_destroy=true
```

The module's dependency graph then destroys resources in the correct order:

1. Ingress (the L7 load balancer begins deprovisioning)
2. A short pause for load balancer resource release
3. n8n Helm release
4. Namespace
5. KEDA
6. GKE node pool and cluster
7. Cloud SQL, Memorystore, GCS
8. The PSA connection is dropped from state (abandoned, see Troubleshooting below), then the PSA address range and VPC are deleted

Most destroys complete in 10 to 20 minutes without intervention.

### Module-created CMEK keys (`create_postgres_kms_key`, `create_redis_kms_key`, `create_gcs_kms_key`, `create_gke_kms_key`)

Module-created Cloud KMS CryptoKeys carry `lifecycle { prevent_destroy = true }`: losing a CMEK key makes the data it protects unrecoverable, so Terraform refuses any plan that would destroy one. This blocks two situations:

1. **Flipping a `create_*_kms_key` switch from `true` back to `false`.** The plan wants to destroy the key and fails. Back out deliberately: first migrate the protected service off the key (for Cloud SQL and Memorystore that means recreating the instance, since neither supports changing CMEK in place), then remove the key from state instead of destroying it:

   ```bash
   terraform state rm 'module.n8n.google_kms_crypto_key.postgres[0]'   # or .redis[0] / .gcs[0] / .gke[0]
   ```

   For GKE, "migrate off the key" means turning application-layer secrets encryption off first, see [Turning GKE secrets encryption off](#turning-gke-secrets-encryption-off) below.

   The key stays in Cloud KMS (a destroyed CryptoKey cannot be re-created under the same name anyway; KMS key material is only ever scheduled for destruction). Schedule its versions for destruction out of band with `gcloud kms keys versions destroy` once nothing encrypted with it must remain readable.

2. **A full `terraform destroy` of a deployment that used a module-created key.** Remove every module-created key (and, if module-created, the key ring) from state first, then destroy the rest. Each enabled `create_*_kms_key` switch has its own address: `google_kms_crypto_key.postgres[0]`, `.redis[0]`, `.gcs[0]`, or `.gke[0]`. List only the ones your deployment created; `terraform state list | grep google_kms` shows them. For example, with module-created Cloud SQL and GKE keys:

   ```bash
   terraform state rm 'module.n8n.google_kms_crypto_key.postgres[0]' 'module.n8n.google_kms_crypto_key.gke[0]' 'module.n8n.google_kms_key_ring.n8n[0]'
   terraform destroy ...
   ```

   Destroying the cluster removes everything encrypted with the GKE key, so the GKE key does not need the decryption steps below first.

### Turning GKE secrets encryption off

`create_gke_kms_key` and `existing_gke_kms_key_id` turn GKE application-layer secrets encryption on. Clearing them does not turn it off. The provider treats the cluster's `database_encryption` setting as computed, so when neither input is set the module stops managing encryption, and the plan shows no change to the cluster. The cluster keeps using the key.

GKE can decrypt a cluster, but the module does not do it for you, because it cannot tell a cluster it encrypted from one encrypted out of band. To turn encryption off:

1. Keep the key, all of its key versions, and the GKE service agent's `roles/cloudkms.cryptoKeyEncrypterDecrypter` grant in place. GKE needs them to decrypt.
2. Decrypt the cluster. Like enabling encryption on an existing cluster, this restarts the control plane while GKE rewrites every Secret, so expect a long-running operation. Google warns that disabling encryption too soon after enabling it can interrupt the initial encryption and leave the control plane unresponsive: wait until the cluster has been stable for more than four hours after enabling before you disable it.

   ```bash
   gcloud container clusters update <cluster> --location <gcp_region> \
     --disable-database-encryption --project <project_id>
   ```

3. Wait for the operation to finish, then confirm the result:

   ```bash
   gcloud container clusters describe <cluster> --location <gcp_region> \
     --format='value(databaseEncryption.state)' --project <project_id>
   ```

   The output must be `DECRYPTED`. Do not run `terraform apply` with the GKE key input still set in the meantime: Terraform would plan to encrypt the cluster again.
4. Clear the input in Terraform:
   - For `existing_gke_kms_key_id`, set it to `null` and apply. The plan shows no change to the cluster.
   - For `create_gke_kms_key`, set it to `false` and remove the key from state first (case 1 above), because `prevent_destroy` rejects a plan that destroys it. Back up the state and record the key ID before `terraform state rm`. To bring the key back under the module later, set `create_gke_kms_key = true` again and import the retained key at its original address (`module.n8n.google_kms_crypto_key.gke[0]`). The same apply removes the module-managed IAM grant, which is safe only after step 3.
5. Retire the key out of band once nothing encrypted with it must stay readable.

While encryption is on, remember that a module-created key rotates every 90 days, and each Secret stays wrapped by the key version that was current when it was last written. Never disable or destroy an older key version the cluster may still use. To move every Secret to the newest version, follow Google's [re-encrypt your Secrets](https://cloud.google.com/kubernetes-engine/docs/how-to/encrypting-secrets#reencrypt-secrets) procedure.

## Troubleshooting

### Private Service Access connection is abandoned, not deleted

By default (`psa_connection_abandon_on_destroy = true`) `terraform destroy` does not delete `google_service_networking_connection.psa` through the servicenetworking API; the resource sets `deletion_policy = "ABANDON"`, so Terraform drops it from state and moves on to the PSA address range and, when the module owns the network, the VPC.

**Why:** that API enforces a producer-side check that fails with `Producer services (e.g. CloudSQL, Cloud Memstore, etc.) are still using this connection` for anywhere from a few minutes to several days after the Cloud SQL and Memorystore instances are actually gone. Google exposes no signal for when the release completes, so no destroy-time pause or retry can make the delete reliable.

**Upgrading:** the provider reads `deletion_policy` from state at destroy time. After moving to a module version with this behavior (or after changing `psa_connection_abandon_on_destroy`), run `terraform apply` once before `terraform destroy`; otherwise the destroy still uses the policy recorded by the previous apply.

**What abandoning does not do:** it does not remove the `servicenetworking-googleapis-com` VPC Network Peering that the connection created. The [Google provider documentation](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/service_networking_connection) and [GCP's VPC documentation](https://cloud.google.com/vpc/docs/create-modify-vpc-networks#deleting_a_network) both state that a remaining peering blocks deletion of the network. A live `examples/small` teardown on 2026-09-17 nevertheless observed `google_compute_network.n8n[0]` delete successfully with only that peering left. Treat that as observed behavior, not a guarantee.

**Per network ownership:**

- `create_network = true` (default): Terraform deletes the PSA address range, then the VPC. If the VPC delete is refused because the peering still references the network, remove the peering at the compute level and re-run destroy:

  ```bash
  gcloud compute networks peerings delete servicenetworking-googleapis-com \
    --network="${CLUSTER}-vpc" \
    --project="$PROJECT"

  terraform destroy -auto-approve \
    -var gke_deletion_protection=false \
    -var postgres_deletion_protection=false \
    -var gcs_force_destroy=true
  ```

- `create_network = false`: the peering stays on your VPC, which the module does not own, while the reserved PSA address range (`google_compute_global_address.psa`) is still module-owned and deleted normally. The peering then references an allocation that no longer exists. If no other producer (another Cloud SQL or Memorystore instance) still uses that network, first try the supported delete once GCP's producer-side release has caught up:

  ```bash
  gcloud services vpc-peerings delete \
    --service=servicenetworking.googleapis.com \
    --network="<your-network>" \
    --project="$PROJECT"
  ```

  If that still reports `Producer services ... are still using this connection` after the release window, fall back to the compute-level peering delete shown above with `--network="<your-network>"`. Google discourages removing the peering directly as a routine path, and the connection may continue to exist on the service producer side.

**Re-deploying onto the same customer-managed VPC:** with the peering left behind, a later `terraform apply` that creates `google_service_networking_connection.psa` again may fail with `Cannot modify allocated ranges in CreateConnection.` (Google provider 6.x). Two ways forward:

- If the connection is shared with anything else on that VPC (another Cloud SQL or Memorystore instance, another team's allocation), set `create_psa = false` with `existing_psa_prerequisites_attestation = true` and manage the range and connection outside the module. Do not import it.
- If the connection belongs exclusively to this deployment and its only reserved range is the module's `<friendly_name_prefix>-n8n-psa`, import it into the new state before applying, then inspect the plan:

  ```bash
  terraform import 'module.n8n.google_service_networking_connection.psa[0]' \
    'projects/<project>/global/networks/<your-network>:servicenetworking.googleapis.com'
  terraform plan
  ```

  A post-import update to `reserved_peering_ranges` force-replaces the connection's full range list with the module's single range, so any range not in the module configuration would be dropped. Only apply when the plan shows no change to `reserved_peering_ranges`, or when the connection's complete range list is exactly the module's.

Recreating the connection may require the original allocated range name, since a service producer that still tracks the previous connection can reject a new one that uses a different range. Do not set the provider's `update_on_creation_fail`: its fallback carries the same range-replacement risk and runs without a plan to inspect.

**Opting out:** `psa_connection_abandon_on_destroy = false` sets `deletion_policy = "DELETE"` so the provider calls the servicenetworking delete API. Because the module always sets `deletion_policy` on this resource, a `deletion_policy` set in your `google` provider block (provider 8.x) does not apply to it after a normal apply. State upgraded from 6.x with no policy is the exception: a refresh fills it from the provider-level value (or `"DELETE"` if none is set), so run a normal apply before destroy (see `docs/upgrading-n8n.md`). Expect the producer-in-use error above unless enough time has passed since the data services were deleted. Google provider 8.1 and later add `deletion_policy = "REMOVE_PEERING"`, which removes the peering only when that API delete is refused specifically because service producer resources still use the connection; other delete failures still surface as errors. The module does not use it yet: it changes destroy behavior, so it needs its own live destroy check.

### Ingress still exists

**Symptom:** `kubernetes_ingress_v1.n8n` fails on destroy with `Ingress (<namespace>/<name>) still exists`.

**Cause:** GKE's Ingress controller keeps the Ingress behind a finalizer until it has removed the L7 load balancer. The module waits up to 20 minutes. A deployment applied with an earlier module version, which waited 5 minutes, switches to 20 minutes on its next `terraform apply`; `terraform destroy` uses the timeout stored in state, so apply first.

**Upgrading:** that first apply plans an in-place update of `kubernetes_ingress_v1.n8n` (`timeouts`). The Kubernetes provider sends the whole Ingress object on an update, so the update removes the finalizer, and can remove controller annotations that are not in the module's configuration, until GKE's controller adds them back. If the Ingress is deleted in that window, Terraform no longer waits for the load balancer cleanup. Run this apply as a normal upgrade, separate from teardown. If you upgrade and destroy in one session (for example with the apply in [Deletion protection](#deletion-protection)), confirm the finalizer is back before you run `terraform destroy`:

```bash
kubectl get ingress n8n-ingress -n "$NS" -o jsonpath='{.metadata.finalizers}'
```

Proceed only when the list contains `networking.gke.io/ingress-finalizer` or `networking.gke.io/ingress-finalizer-V2`. If neither appears, wait a minute and check again. If neither appears after several minutes, stop and check the Ingress events (`kubectl describe ingress n8n-ingress -n "$NS"`) before you destroy.

**Fix:** Kubernetes keeps deleting the Ingress after Terraform stops waiting. Re-run `terraform destroy` with the same variables.

### Namespace stuck in Terminating

**Symptom:** the namespace stays in `Terminating` for more than 10 minutes, or `kubernetes_namespace.n8n` fails on destroy with `context deadline exceeded`.

Several minutes in `Terminating` is normal. GKE removes load-balancer backend objects, such as network endpoint groups, while the namespace terminates. The module waits up to 10 minutes for this. A deployment applied with an earlier module version, which waited 2 minutes, switches to 10 minutes on its next `terraform apply`. `terraform destroy` uses the timeout stored in state, so apply first; the apply in [Deletion protection](#deletion-protection) does this.

**First, check whether deletion is still progressing:**

```bash
kubectl get namespace "$NS" -o jsonpath='{range .status.conditions[*]}{.type}={.status}: {.message}{"\n"}{end}'
kubectl api-resources --verbs=list --namespaced -o name \
  | xargs -n 1 kubectl get -n "$NS" -o name
```

If any of these commands reports an error (for example `Forbidden`), the list of remaining objects is incomplete. Repeat the check over a few minutes. If the list is still shrinking, wait, then re-run `terraform destroy` with the same variables. A Terraform timeout only ends Terraform's wait. Kubernetes keeps deleting the namespace.

**Cause, when deletion has stopped:** orphaned custom resources (e.g. KEDA ScaledObjects) with finalizers from controllers that have already been uninstalled.

**Fix:** remove only the finalizers whose controller is gone. Removing a finalizer while its controller is still running skips the controller's cleanup and can leave cloud resources behind. There is no undo.

1. List the remaining objects that carry finalizers, and the finalizers on each:

   ```bash
   kubectl api-resources --verbs=list --namespaced -o name | while read RESOURCE; do
     kubectl get "$RESOURCE" -n "$NS" \
       -o jsonpath='{range .items[?(@.metadata.finalizers)]}{@.kind}/{@.metadata.name}: {@.metadata.finalizers}{"\n"}{end}'
   done
   ```

2. For each object, identify the controller that owns each finalizer. If you can restore that controller (for example reinstall KEDA), do that and let it finish the cleanup.
3. If the controller cannot be restored, confirm its external cleanup is done, then run `kubectl edit -n "$NS" <resource>/<name>` and delete only that controller's entry from `metadata.finalizers`. Leave other finalizers in place.

If the cluster itself is already being destroyed, the namespace object is going away with it; in that case remove it from state (below) rather than waiting on the Kubernetes API.

### GCS bucket delete fails because it is not empty

**Symptom:** `terraform destroy` fails to delete `google_storage_bucket.n8n` because it still contains n8n binary data.

**Fix:** destroy with `-var gcs_force_destroy=true` (shown above), which lets Terraform delete the bucket and its contents.

### Removing stuck resources from Terraform state

If a resource was already deleted outside Terraform (e.g. a namespace force-deleted via `kubectl`, or a peering removed with `gcloud`) and Terraform cannot refresh it:

```bash
# List all resources in state
terraform state list

# Remove a specific resource from state (does NOT delete the actual resource)
terraform state rm <resource_address>

# Example: remove a namespace that was force-deleted via kubectl
terraform state rm module.n8n.kubernetes_namespace.n8n
```

After removing the resource from state, re-run `terraform destroy` for the remaining resources.

## Why

`terraform-aws-n8n` #217 (merged 2026-12-04) and `terraform-azurerm-n8n` #102
(merged 2026-12-09) added `create_kubernetes_resources`: an opt-in mode in
which Terraform provisions cloud resources only and makes no Kubernetes API
call. A cluster operator then installs the controllers and n8n with Helm,
Argo CD, or Flux. Azure #102 lists "port infrastructure-only mode to
`terraform-google-n8n`" as its follow-up. This module has none of it (no
match for `create_kubernetes_resources`, `infrastructure-only`, or
`n8n_helm_values` anywhere in the tree).

## What changes

- Add `create_kubernetes_resources` (default `true`, `nullable = false`).
  When `false`, no `kubernetes_*`, `kubectl_manifest`, or `helm_release`
  resource has an instance, and an unconfigured `kubernetes`, `helm`, and
  `kubectl` provider plans and applies cleanly.
- Move the Helm values out of `helm_release.n8n` into `local.n8n_helm_values`,
  read by the release and by new sensitive outputs `n8n_helm_values`,
  `n8n_chart_repository`, `n8n_chart_version`. Mirror the release's two
  plan-time preconditions (worker-pool chart support, n8n 3.x image) on the
  values output.
- In the new mode the operator owns every application Secret. The module
  generates no task-runner token and rejects literal credentials that would
  only reach Terraform state (hard validation, not a warning).
- Keep every Google Cloud resource that does not depend on a Kubernetes
  object: GKE, Cloud SQL, Memorystore, GCS and its HMAC key, KMS, the Workload
  Identity binding, the static IP, Cloud DNS records, the pre-shared SSL
  certificate, and the Cloud Armor policy. These stay governed by
  `create_ingress` and the DNS inputs; the new switch does **not** override
  `create_ingress` (same as Azure, unlike AWS).
- Add outputs for the four CRD-backed objects the operator would otherwise
  hand-write: `BackendConfig`, `FrontendConfig`, `ManagedCertificate`, and
  the KEDA Redis `TriggerAuthentication`.
- Add outputs for the values the operator needs to build the Secrets
  (Memorystore AUTH string and CA, task-runner token is operator-generated)
  and the Kubernetes ServiceAccount name.
- Add `moved` blocks in a new `refactoring.tf` for each resource that gains
  a `count` (exact list derived in design.md decision 8 / tasks.md task 2).
- New `examples/infrastructure-only`, `docs/infrastructure-only.md`,
  `tests/infrastructure-only.tftest.hcl`, CI matrix, `Taskfile.yml`,
  `scripts/check-example-parity.sh`, and a `smoke-test.sh` option for modes
  with no module-installed KEDA, Ingress, or StorageClass.

## Capabilities

### Modified capabilities

- `kubernetes-ownership`: new ownership level above `create_namespace` /
  `create_ingress`; operator-owned Secrets; values and manifest outputs.
- `infrastructure-ownership`: states which Google Cloud resources stay
  module-owned in the mode.
- `module-interface`: new input, new outputs, `moved` blocks.
- `operator-docs`: new guide and example.
- `release-verification`: provider-less plan/apply proof, byte-identity
  assertion, live default-path upgrade and live infrastructure-only deploy.

## Impact

Touches `variables.tf`, `locals.tf`, `n8n.tf`, `crds.tf`, `keda.tf`,
`scaling.tf`, `observability.tf`, `controllers.tf`, `dns.tf` (read-only
review; no gating change expected), `outputs.tf`, a new `refactoring.tf`,
`modules/controllers` (no new input expected), `tests/`, a new example,
`docs/`, `README.md`, `AGENTS.md`, `CHANGELOG.md` (Added, with an upgrade note because
addresses change), `.github/workflows/terraform-tests.yml`,
`.github/ISSUE_TEMPLATE/bug.yml`, `Taskfile.yml`, and
`scripts/check-example-parity.sh`.

**Stability:** minor-only. Three resources gain a `count`, so their
addresses change; `moved` blocks cover each one. No default, input, or output
is removed. Setting the switch to `false` on a live deployment is
destructive and has no migration path; the docs say so.

**Chart baseline:** this module is already on chart `2.0.0` (#53), the same
baseline as AWS #217 and Azure #102, so their values and both
`helm_release` preconditions carry over directly. See design.md "Chart
baseline".

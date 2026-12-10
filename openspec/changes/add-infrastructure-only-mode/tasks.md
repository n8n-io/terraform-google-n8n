## Tasks

- [x] 1. Read every Kubernetes-API resource and fix the literal credentials to
      reject: `n8n_license_key`, `n8n_encryption_key`, `redis_password`,
      `n8n_database_password`, `gcs_hmac_secret`. No new `*_secret_ref` input
      was needed; the module already has refs for each.
- [x] 2. `moved` list: `helm_release.n8n`, `random_password.task_runner_token`,
      `kubernetes_secret_v1.n8n_task_runner_token` (everything else already had
      a `count`).
- [x] 3. `create_kubernetes_resources` in `variables.tf` with validations.
- [x] 4. `local.n8n_helm_values`; gated `helm_release.n8n`; `n8n_helm_values`
      (sensitive), `n8n_chart_repository`, `n8n_chart_version` outputs; the
      worker-pools and n8n 3.x image preconditions mirrored on the output.
- [x] 5. Gated namespace, ServiceAccount, Secrets, task-runner token, PDBs,
      HPA, redis exporter, `redis_auth` Secret and gate, trigger auth, Ingress,
      CRs, and `time_sleep.wait_for_lb_cleanup`.
- [x] 6. `controllers.tf` passes gated `install_keda` /
      `create_pd_balanced_storage_class`; `modules/controllers` needs no new
      input.
- [x] 7. CRD bodies are shared locals; four manifest outputs; `static_ip_name`,
      `ssl_certificate_name`, `cloud_armor_policy_name`,
      `n8n_service_account_name`, `n8n_secret_names`, `redis_auth_string`,
      `redis_server_ca_pem`, `n8n_ca_bundle_pem` outputs.
- [x] 8. `lb_ingress_ip`, `redis_exporter_service_name`, the PDB selectors and
      every other reference to a gated resource are safe with no instance.
- [x] 9. `refactoring.tf`; `AGENTS.md` and `CHANGELOG.md` updated.
- [x] 10. `tests/infrastructure-only.tftest.hcl` (18 runs). The in-suite
      byte-identity assertion against `helm_release.n8n[0].values[0]` is not
      expressible under mocks (open question 1); manifest outputs are asserted
      byte-identical to the applied `yaml_body` instead.
- [x] 11. `examples/infrastructure-only` registered in the CI matrices,
      `Taskfile.yml`, `bug.yml`, `scripts/check-example-parity.sh`,
      `scripts/check-variable-banners.sh` and `AGENTS.md`.
- [x] 12. `docs/infrastructure-only.md`; `docs/shared-responsibility.md` and the
      README link to it.
- [x] 13. `tests/scripts/smoke-test.sh`: no change needed. The default
      StorageClass check is satisfied by GKE's own `standard-rwo`, KEDA and
      Ingress checks skip or read the operator's objects by the same names.
- [x] 14. Provider-less proof: an isolated configuration with `kubernetes`,
      `helm`, `kubectl` and `time` at `count = 0` and no provider block:
      `terraform init`, `plan` and `apply` exit 0.
- [x] 15. Checkov: `tests/scripts/check-checkov.sh` clean on both passes; no new
      count-gated root resource needed registering.
- [x] 16. Local loop at this head, Terraform 1.17.3: `fmt -check`, `validate`,
      root `terraform test` (755 passed), every example's `terraform test`,
      `tflint` (root and the new example), `terraform-docs --output-check`,
      `check-checkov.sh`, `check-variable-banners.sh`,
      `check-example-parity.sh`, `markdownlint-cli2`. Not run: the 1.13.0
      floor, `check-n8n-chart.sh` (values unchanged).
- [x] 17. Live default-path upgrade on `examples/small`, main `db6fe51` to this
      branch: plan 0/0/0 with only the three `moved` notices; Helm revision,
      pods, Secret resourceVersions, Ingress IP and values hash unchanged;
      `n8n_helm_values` and the three CRD manifest outputs equal the live
      objects; rollback plan empty; destroy clean.
- [x] 18. Live infrastructure-only deploy and documented teardown: 31 resources,
      none Kubernetes; empty plan before and after the operator install;
      `helm get values` equals `n8n_helm_values`; pods Ready; HTTPS 200;
      deleting the Ingress first made `terraform destroy` succeed first try
      (design decision 9). Fixed two README steps that assumed Redis outputs
      the example's defaults leave null.
- [x] 19. Local commit only. No push or PR without explicit approval.

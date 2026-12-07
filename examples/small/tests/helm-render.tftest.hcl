# Renders the Helm values this example sends to helm_release.n8n against the
# pinned chart, as a check that a real caller's wiring renders.
# tests/scripts/check-helm-render.sh runs this file with
# `terraform test -verbose -json`, lifts the planned values out of the plan
# and runs `helm template` on them. The run asserts nothing itself; a plain
# `terraform test` only checks that it plans. Coverage of the module's input
# combinations lives in the repo root's tests/helm-render.tftest.hcl.
#
# helm_release.values is unknown under plan mocks unless every computed value
# the values map reads is pinned (AGENTS.md's "Known mock provider
# limitations"), which is what the overrides below do, addressed through
# module.n8n since a parent's run blocks can target a child module's internal
# resources for override_resource even though they cannot assert on them
# (AGENTS.md). examples/medium/tests/helm-render.tftest.hcl is identical
# except for its own sizing-tier variables; keep the two in step.

mock_provider "google" {
  mock_data "google_container_cluster" {
    defaults = {
      endpoint        = "10.0.0.2"
      networking_mode = "VPC_NATIVE"
      master_auth = [{
        client_certificate        = ""
        client_certificate_config = []
        client_key                = ""
        cluster_ca_certificate    = "ZmFrZS1jYQ=="
      }]
      workload_identity_config = [{ workload_pool = "test-project.svc.id.goog" }]
    }
  }

  override_resource {
    target          = module.n8n.google_sql_database_instance.n8n
    override_during = plan
    values          = { private_ip_address = "10.1.2.3" }
  }

  override_resource {
    target          = module.n8n.google_storage_hmac_key.n8n
    override_during = plan
    values          = { access_id = "GOOG1EZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZ" }
  }

  override_resource {
    target          = module.n8n.google_service_account.n8n
    override_during = plan
    values = {
      email = "n8n-test@test-project.iam.gserviceaccount.com"
      name  = "projects/test-project/serviceAccounts/n8n-test@test-project.iam.gserviceaccount.com"
      id    = "projects/test-project/serviceAccounts/n8n-test@test-project.iam.gserviceaccount.com"
    }
  }

  override_resource {
    target          = module.n8n.google_redis_instance.n8n
    override_during = plan
    values = {
      host        = "10.1.2.4"
      port        = 6379
      auth_string = "not-a-real-redis-auth-token-0123456789"
    }
  }
}
mock_provider "google-beta" {}
mock_provider "kubernetes" {
  override_resource {
    target          = module.n8n.kubernetes_namespace.n8n
    override_during = plan
    values          = { metadata = { generate_name = "", generation = 0, name = "n8n", resource_version = "1", uid = "00000000-0000-0000-0000-000000000000" } }
  }
  override_resource {
    target          = module.n8n.kubernetes_secret.n8n
    override_during = plan
    values          = { metadata = { generate_name = "", generation = 0, name = "n8n-core-secret", namespace = "n8n", resource_version = "1", uid = "00000000-0000-0000-0000-000000000000" } }
  }
  override_resource {
    target          = module.n8n.kubernetes_secret.n8n_db
    override_during = plan
    values          = { metadata = { generate_name = "", generation = 0, name = "n8n-db-secret", namespace = "n8n", resource_version = "1", uid = "00000000-0000-0000-0000-000000000000" } }
  }
  override_resource {
    target          = module.n8n.kubernetes_secret.n8n_license
    override_during = plan
    values          = { metadata = { generate_name = "", generation = 0, name = "n8n-license-secret", namespace = "n8n", resource_version = "1", uid = "00000000-0000-0000-0000-000000000000" } }
  }
  override_resource {
    target          = module.n8n.kubernetes_secret.n8n_s3
    override_during = plan
    values          = { metadata = { generate_name = "", generation = 0, name = "n8n-s3-secret", namespace = "n8n", resource_version = "1", uid = "00000000-0000-0000-0000-000000000000" } }
  }
  override_resource {
    target          = module.n8n.kubernetes_secret_v1.n8n_task_runner_token
    override_during = plan
    values          = { metadata = { generate_name = "", generation = 0, name = "n8n-task-runner-token", namespace = "n8n", resource_version = "1", uid = "00000000-0000-0000-0000-000000000000" } }
  }
}
mock_provider "kubectl" {}
mock_provider "helm" {}
mock_provider "random" {}
mock_provider "time" {}

variables {
  project_id      = "test-project"
  n8n_fqdn        = "n8n.test.example.com"
  n8n_license_key = "test-license-key-not-real"
}

run "helm_values_are_planned" {
  command = plan
}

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
mock_provider "kubernetes" {}
mock_provider "kubectl" {}
mock_provider "helm" {}

variables {
  project_id      = "test-project"
  n8n_fqdn        = "n8n.test.example.com"
  n8n_license_key = "test-license-key-not-real"
}

run "helm_values_are_planned" {
  command = plan
}

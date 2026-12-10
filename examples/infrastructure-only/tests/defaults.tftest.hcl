# Plan-time tests for the infrastructure-only example using mocked providers.
#
# Exercises the module wiring without contacting Google Cloud. The example
# declares no kubernetes, helm or kubectl provider; those are mocked here only
# because the module requires them.
#
# Run: terraform test
#   (from examples/infrastructure-only/ - requires terraform >= 1.13)

mock_provider "google" {}
mock_provider "google-beta" {}
mock_provider "kubernetes" {}
mock_provider "kubectl" {}
mock_provider "helm" {}

variables {
  project_id = "test-project"
  n8n_fqdn   = "n8n.test.example.com"
}

run "defaults_produce_valid_plan" {
  command = plan

  assert {
    condition     = output.n8n_url == "https://n8n.test.example.com"
    error_message = "The example must plan with only project_id and n8n_fqdn set."
  }
}

run "operator_inputs_are_published_as_outputs" {
  command = plan

  assert {
    condition     = output.n8n_secret_names.core == "n8n-enterprise-secrets" && output.n8n_secret_names.task_runner_token == "n8n-task-runner-token"
    error_message = "The example must publish the Secret names the operator creates."
  }

  assert {
    condition     = output.n8n_service_account_name == "n8n" && output.n8n_chart_repository != "" && output.n8n_chart_version != ""
    error_message = "The example must publish the ServiceAccount, chart repository and chart version."
  }

  # No license input by default: the module's built-in n8n-license-secret
  # applies, as in the AWS and Azure examples.
  assert {
    condition     = var.n8n_license_key_secret_ref == null && output.n8n_secret_names.license == "n8n-license-secret"
    error_message = "The example must default to no license reference and publish the built-in license Secret name the operator creates."
  }

  assert {
    condition     = output.redis_exporter_service_name == null
    error_message = "The Redis exporter is a Kubernetes resource and must not exist in this example."
  }
}

# A caller-named license Secret plans cleanly. The effective Secret name that
# reaches the Helm values is asserted in the root suite
# (tests/infrastructure-only.tftest.hcl), where the local is addressable.
run "caller_named_license_secret_plans" {
  command = plan

  variables {
    n8n_license_key_secret_ref = {
      name = "my-license"
      key  = "key"
    }
  }

  assert {
    condition     = output.n8n_url == "https://n8n.test.example.com"
    error_message = "A caller-named license Secret must be accepted by the example."
  }
}

run "additional_domains_reach_hosts_and_backup_inputs_plan" {
  command = plan

  variables {
    n8n_additional_domains                  = ["n8n.alias.example.com"]
    postgres_backup_retained_backups        = 14
    postgres_transaction_log_retention_days = 3
  }

  assert {
    condition     = contains(output.n8n_ingress_hosts, "n8n.alias.example.com")
    error_message = "n8n_additional_domains must reach the module and the ingress host list."
  }
}

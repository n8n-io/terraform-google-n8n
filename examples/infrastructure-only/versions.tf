terraform {
  required_version = ">= 1.13"

  # kubernetes, helm and kubectl are declared (the module requires them, and
  # `terraform test` needs the sources to mock them) but deliberately never
  # configured in providers.tf: in infrastructure-only mode
  # (create_kubernetes_resources = false) the module creates no resource that
  # uses them, so Terraform never contacts a cluster.
  required_providers {
    google = {
      source = "hashicorp/google"
      # ~> 8.9 matches the root module's constraint (see its versions.tf);
      # the module creates the GKE cluster without a default node pool,
      # which needs google provider 8.9.0 (n8n-io/terraform-google-n8n#55);
      # the module was otherwise checked against google provider v8.7.0.
      version = "~> 8.9"
    }
    google-beta = {
      source  = "hashicorp/google-beta"
      version = "~> 8.9"
    }
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = "~> 3.0"
    }
    helm = {
      source  = "hashicorp/helm"
      version = "~> 3.0"
    }
    kubectl = {
      source  = "gavinbunney/kubectl"
      version = "~> 1.14"
    }
  }
}

terraform {
  required_version = ">= 1.13"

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
    godaddy-dns = {
      source = "veksh/godaddy-dns"
      # Pinned to the 0.3.x line: the veksh/godaddy-dns community provider is
      # still on its 0.x release train, so minor bumps may be breaking.
      # Re-evaluate when 1.0 ships.
      version = "~> 0.3"
    }
  }
}

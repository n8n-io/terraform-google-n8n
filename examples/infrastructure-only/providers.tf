provider "google" {
  project = var.project_id
  region  = var.gcp_region
}

# google-beta mirrors the google provider configuration; the module uses it
# only to materialize Google-managed service agents (google_project_service_identity)
# before granting CMEK key IAM.
provider "google-beta" {
  project = var.project_id
  region  = var.gcp_region
}

# Deliberately no kubernetes, helm or kubectl provider block. With
# create_kubernetes_resources = false the module creates nothing that needs
# one, so a first apply needs no cluster endpoint, no kubeconfig and no token
# to exist. You install the controllers and n8n yourself; see README.md.

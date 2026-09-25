# Data plane: NL
#
# Holds unregulated tenants only. The regulated FR tenant is refused here -- that refusal is the headline demo.
#
# Compare this file with ../data-plane-fr/main.tf. The difference is one
# variable. That is the entire point: jurisdictions are a parameter, not a
# fork of the codebase.

provider "scaleway" {
  region     = local.region
  zone       = local.zone
  project_id = var.project_id
}

locals {
  # Derived, never typed twice. The data-plane module holds the same map and is
  # the authority; these exist only to configure the scaleway provider, which
  # must be resolvable before any module runs.
  region = { fr = "fr-par", nl = "nl-ams", pl = "pl-waw" }[var.jurisdiction]
  zone   = { fr = "fr-par-1", nl = "nl-ams-1", pl = "pl-waw-1" }[var.jurisdiction]
}

module "data_plane" {
  source = "../../../modules/data-plane"

  jurisdiction          = var.jurisdiction
  cluster_name          = var.cluster_name
  tenants               = var.tenants
  allowed_secret_stores = var.allowed_secret_stores
  node_type             = var.node_type
  node_count            = var.node_count
  observability_enabled = var.observability_enabled
}

# First run is two-stage; see README "Why one root module per plane".
#
#   terraform apply -target=module.data_plane.module.cluster
#   terraform apply

provider "kubernetes" {
  host                   = module.data_plane.host
  cluster_ca_certificate = base64decode(module.data_plane.cluster_ca_certificate)
  token                  = module.data_plane.token
}

provider "helm" {
  kubernetes {
    host                   = module.data_plane.host
    cluster_ca_certificate = base64decode(module.data_plane.cluster_ca_certificate)
    token                  = module.data_plane.token
  }
}

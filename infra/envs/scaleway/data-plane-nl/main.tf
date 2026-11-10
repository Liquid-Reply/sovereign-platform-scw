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
  min_nodes             = var.min_nodes
  max_nodes             = var.max_nodes
  observability_enabled = var.observability_enabled
  git_repo_url          = var.git_repo_url
  git_revision          = var.git_revision
  reconciler_image      = var.reconciler_image
  k8s_version           = var.k8s_version
  cni                   = var.cni
  create_registry       = var.create_registry

  delete_additional_resources = var.delete_additional_resources
}

# First run is two-stage; see the README runbook.
#
#   terraform apply -target=module.data_plane.module.cluster \
#                   -target=module.data_plane.scaleway_registry_namespace.plane
#   # push the reconciler image to the registry that created
#   terraform apply
#
# Stage one is every resource that needs only the scaleway provider. The
# kubernetes and helm providers below are configured from the cluster's own
# outputs, so they cannot resolve until it exists.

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

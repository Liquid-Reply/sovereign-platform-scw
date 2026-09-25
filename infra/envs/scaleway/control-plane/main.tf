provider "scaleway" {
  region     = var.region
  zone       = var.zone
  project_id = var.project_id
}

module "control_plane" {
  source = "../../../modules/control-plane"

  cluster_name = var.cluster_name
  region       = var.region
  zone         = var.zone
  git_repo_url = var.git_repo_url
  node_type    = var.node_type
  node_count   = var.node_count
}

# Configured from resources created in this same apply. Terraform cannot plan
# these until the cluster exists, so the first run is two-stage:
#
#   terraform apply -target=module.control_plane.module.cluster
#   terraform apply
#
# Subsequent runs are a single apply. This is a known Terraform limitation, not
# a quirk of this repo.
provider "kubernetes" {
  host                   = module.control_plane.host
  cluster_ca_certificate = base64decode(module.control_plane.cluster_ca_certificate)
  token                  = module.control_plane.token
}

provider "helm" {
  kubernetes {
    host                   = module.control_plane.host
    cluster_ca_certificate = base64decode(module.control_plane.cluster_ca_certificate)
    token                  = module.control_plane.token
  }
}

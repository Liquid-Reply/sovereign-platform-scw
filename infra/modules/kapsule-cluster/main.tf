# A single Scaleway Kapsule cluster and its network.
#
# Lifted from the flat scaleway-vcluster config and parameterised by region so
# it can be instantiated once per jurisdiction. Nothing here knows about
# sovereignty -- it is deliberately boring infrastructure. The jurisdiction
# claim is made one level up, in the data-plane module, and is derived from
# var.region so it cannot drift from where the hardware actually is.

# No data "scaleway_k8s_version" here, though checking the version at plan time
# would be worth a lot: it is the field that broke the first apply.
#
# It cannot be done from this one variable. The version data source is keyed on
# an exact patch ("1.36.5" -- "1.36" returns "resource version with ID 1.36 is
# not found"), while a cluster with auto_upgrade enabled must be given a minor
# ("1.36") because Scaleway owns the patch from then on. Taking the patch as
# input and deriving the minor would put a patch number in the config that goes
# stale on Scaleway's schedule, not ours.
#
# So the liveness check lives in ./infra/preflight.sh, which asks the API what
# the region offers before anything is applied. That is what caught k8s_version
# = "1.32" being retired.

resource "scaleway_vpc_private_network" "main" {
  name   = var.private_network_name != "" ? var.private_network_name : "${var.cluster_name}-pn"
  region = var.region
  tags   = concat(["terraform", "kubernetes"], var.tags)
}

resource "scaleway_k8s_cluster" "main" {
  name                        = var.cluster_name
  region                      = var.region
  version                     = var.k8s_version
  cni                         = var.cni
  private_network_id          = scaleway_vpc_private_network.main.id
  delete_additional_resources = var.delete_additional_resources
  tags                        = concat(["terraform"], var.tags)

  autoscaler_config {
    disable_scale_down              = false
    scale_down_delay_after_add      = "10m"
    scale_down_unneeded_time        = "10m"
    estimator                       = "binpacking"
    expander                        = "least_waste"
    ignore_daemonsets_utilization   = false
    balance_similar_node_groups     = true
    expendable_pods_priority_cutoff = -10
  }

  auto_upgrade {
    enable                        = true
    maintenance_window_day        = "sunday"
    maintenance_window_start_hour = 2
  }
}

resource "scaleway_k8s_pool" "main" {
  cluster_id = scaleway_k8s_cluster.main.id
  region     = var.region
  zone       = var.zone
  name       = var.pool_name
  node_type  = var.node_type
  size       = var.node_count

  autoscaling = var.autoscaling_enabled
  autohealing = var.autohealing_enabled
  min_size    = var.min_nodes
  max_size    = var.max_nodes

  tags = concat(["terraform"], var.tags)

  upgrade_policy {
    max_unavailable = 1
    max_surge       = 0
  }
}

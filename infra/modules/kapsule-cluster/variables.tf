variable "cluster_name" {
  description = "Name of the Kapsule cluster"
  type        = string
}

variable "region" {
  description = "Scaleway region. This is the physical location that makes the jurisdiction claim true."
  type        = string

  validation {
    condition     = contains(["fr-par", "nl-ams", "pl-waw"], var.region)
    error_message = "region must be one of: fr-par, nl-ams, pl-waw."
  }
}

variable "zone" {
  description = "Scaleway zone, must be inside var.region"
  type        = string
}

variable "k8s_version" {
  description = <<-EOT
    Kubernetes minor version (auto_upgrade is enabled, so x.y is enough).

    Kapsule supports the last three minor releases and deprecates each after
    about twelve months, so any default here rots. This one was 1.32, which was
    already unavailable by the time the first apply was attempted. Run
    ./infra/preflight.sh to list what the region actually offers today, and set
    this explicitly rather than trusting the default.
  EOT
  type        = string
  default     = "1.36"

  validation {
    # x.y, not x.y.z. auto_upgrade is enabled, and Scaleway owns the patch
    # level from then on: "When enabling auto upgrades, the version field takes
    # a minor version like x.y". preflight.sh prints exact versions because
    # that is what the API returns, so dropping the patch is an easy step to
    # miss -- hence a message rather than an API error later.
    condition     = can(regex("^[0-9]+\\.[0-9]+$", var.k8s_version))
    error_message = "k8s_version must be a minor version like \"1.36\", not a patch like \"1.36.5\": auto_upgrade is enabled, so Scaleway manages the patch level."
  }
}

variable "cni" {
  description = "CNI plugin"
  type        = string
  default     = "cilium"

  validation {
    condition     = contains(["cilium", "calico", "kilo"], var.cni)
    error_message = "CNI must be one of: cilium, calico, kilo."
  }
}

variable "node_type" {
  description = "Instance type for the default pool"
  type        = string
  default     = "DEV1-M"
}

variable "node_count" {
  description = "Initial node count"
  type        = number
  default     = 3
}

variable "min_nodes" {
  description = "Autoscaling floor"
  type        = number
  default     = 1

  validation {
    condition     = var.min_nodes >= 0
    error_message = "min_nodes must be >= 0."
  }
}

variable "max_nodes" {
  description = "Autoscaling ceiling"
  type        = number
  default     = 10

  validation {
    condition     = var.max_nodes >= var.min_nodes
    error_message = "max_nodes must be >= min_nodes."
  }
}

variable "autoscaling_enabled" {
  type    = bool
  default = true
}

variable "autohealing_enabled" {
  type    = bool
  default = true
}

# false keeps every volume the CSI driver provisioned after the cluster is gone.
# That is the right default for a plane holding tenant data -- a destroy should
# not be able to take persistent volumes with it -- and it is a cost leak for an
# ephemeral one. Tearing down the first FR plane left two 5 GiB vcluster PVCs
# behind, detached and still billed, with nothing naming them but a dead
# cluster's UUID. Ephemeral planes should set this true; see first-apply.tfvars.
variable "delete_additional_resources" {
  description = "On destroy, let Scaleway delete volumes and load balancers the cluster created. false orphans them."
  type        = bool
  default     = false
}

variable "pool_name" {
  type    = string
  default = "default-pool"
}

variable "private_network_name" {
  description = "VPC private network name; defaults to {cluster_name}-pn"
  type        = string
  default     = ""
}

variable "tags" {
  type    = list(string)
  default = []
}

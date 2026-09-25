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
  description = "Kubernetes minor version (auto_upgrade is enabled, so x.y)"
  type        = string
  default     = "1.32"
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

variable "delete_additional_resources" {
  description = "Delete volumes and load balancers when the cluster is destroyed"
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

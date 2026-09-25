variable "jurisdiction" {
  description = <<-EOT
    The member state this plane sits in. Every tenant namespace created here is
    stamped with it. This is the value Kyverno compares against at admission,
    so it is the single most important input in the module.
  EOT
  type        = string

  validation {
    condition     = contains(["fr", "nl", "pl"], var.jurisdiction)
    error_message = "jurisdiction must be a member state (fr, nl, pl). 'eu' is not a jurisdiction."
  }
}

variable "label_prefix" {
  description = "Domain prefix for sovereignty labels. Change with the CRD group."
  type        = string
  default     = "sovereignty.liquidreply.io"
}

variable "vclusters" {
  description = <<-EOT
    Tenants to place in THIS plane. Key is the tenant name.

    Note what is absent: there is no per-tenant jurisdiction field here. A
    tenant's jurisdiction decides which plane it appears in, so by the time
    Terraform is placing it, the answer is var.jurisdiction. Putting a
    jurisdiction on each entry would let the two disagree.
  EOT
  type = map(object({
    cpu_limit                   = optional(string, "1000m")
    memory_limit                = optional(string, "2Gi")
    storage_size                = optional(string, "5Gi")
    storage_class               = optional(string, "scw-bssd")
    isolation_enabled           = optional(bool, true)
    resource_quota_cpu          = optional(string, "10")
    resource_quota_memory       = optional(string, "20Gi")
    resource_quota_cpu_limit    = optional(string, "20")
    resource_quota_memory_limit = optional(string, "40Gi")
  }))
  default = {}
}

variable "vcluster_chart_version" {
  type    = string
  default = "0.30.4"
}

variable "service_cidr" {
  description = "Must match the host cluster's service CIDR; Kapsule's default is 10.32.0.0/12."
  type        = string
  default     = "10.32.0.0/12"
}

variable "depends_on_ready" {
  description = "Opaque value to sequence this module after the node pool exists."
  type        = string
  default     = ""
}

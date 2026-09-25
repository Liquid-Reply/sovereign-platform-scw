variable "jurisdiction" {
  description = "Member state. Drives the plane identity, the namespace labels and every policy comparison."
  type        = string

  validation {
    condition     = contains(["fr", "nl", "pl"], var.jurisdiction)
    error_message = "jurisdiction must be a member state (fr, nl, pl). 'eu' is not a jurisdiction."
  }
}

variable "cluster_name" {
  type = string
}

variable "tenants" {
  description = "Tenants placed in this plane. Same shape as vcluster-fleet."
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

variable "allowed_storage_classes" {
  description = "Storage classes backed by media inside this jurisdiction."
  type        = list(string)
  default     = ["scw-bssd", "scw-bssd-retain"]
}

variable "allowed_secret_stores" {
  description = "ExternalSecrets SecretStores whose backend is inside this jurisdiction."
  type        = list(string)
  default     = []
}

variable "label_prefix" {
  type    = string
  default = "sovereignty.liquidreply.io"
}

variable "kyverno_chart_version" {
  description = "Policies use validate.failureAction, which needs Kyverno >= 1.12."
  type        = string
  default     = "3.2.6"
}

variable "observability_enabled" {
  description = <<-EOT
    Run Prometheus inside this plane. Deliberately in-plane rather than a
    separate observability plane: telemetry is a component that touches tenant
    data, and keeping it here means it never crosses the boundary at all.
  EOT
  type        = bool
  default     = true
}

variable "kube_prometheus_stack_version" {
  type    = string
  default = "62.7.0"
}

variable "node_type" {
  type    = string
  default = "DEV1-M"
}

variable "node_count" {
  type    = number
  default = 3
}

variable "tags" {
  type    = list(string)
  default = []
}

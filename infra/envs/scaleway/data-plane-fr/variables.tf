variable "project_id" {
  description = "Scaleway project ID. Set via TF_VAR_project_id; never commit it."
  type        = string
}

variable "jurisdiction" {
  description = "Member state this plane serves. Changing it moves the cluster to another country."
  type        = string
  default     = "fr"

  validation {
    condition     = contains(["fr", "nl", "pl"], var.jurisdiction)
    error_message = "jurisdiction must be a member state (fr, nl, pl). 'eu' is not a jurisdiction."
  }
}

variable "cluster_name" {
  type    = string
  default = "sovereignty-data-fr"
}

variable "tenants" {
  description = "Tenants whose Tenant CR names jurisdiction.primary = fr."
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
  default = {
    team-data-platform = {}
    team-research      = {}
  }
}

variable "allowed_secret_stores" {
  type    = list(string)
  default = ["eso-fr"]
}

variable "node_type" {
  type    = string
  default = "DEV1-M"
}

variable "node_count" {
  type    = number
  default = 2
}

variable "observability_enabled" {
  description = "In-plane Prometheus. Keeping telemetry here is what makes auditor question 1 answerable."
  type        = bool
  default     = true
}

variable "git_repo_url" {
  description = "Repository Flux pulls from. The plane dials out to this and nothing else."
  type        = string
  default     = ""
}

variable "git_revision" {
  type    = string
  default = "main"
}

variable "reconciler_image" {
  description = "Prefer a registry inside this jurisdiction; see DEGRADATION.md."
  type        = string
  default     = "ghcr.io/REPLACE-ME/sovereignty-reconciler:v0.2.0"
}

variable "k8s_version" {
  description = "Set this from ./infra/preflight.sh; Kapsule keeps only the last three minors."
  type        = string
  default     = "1.36"
}

variable "cni" {
  type    = string
  default = "cilium"
}

# Whether a destroy may take this plane's persistent volumes with it. Default
# false, because on a plane holding tenant data it must not. An ephemeral plane
# wants true, or every teardown leaves detached volumes billing behind it.
variable "delete_additional_resources" {
  type    = bool
  default = false
}

variable "create_registry" {
  description = "Create a registry namespace in this region for this plane's images."
  type        = bool
  default     = true
}

variable "min_nodes" {
  type    = number
  default = 1
}

# The autoscaler ceiling, which is what actually bounds the bill.
variable "max_nodes" {
  type    = number
  default = 10
}

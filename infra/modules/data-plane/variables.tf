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
  description = <<-EOT
    Chart 3.3.4 ships Kyverno v1.13.2, which is the version kind/up.sh installs
    (KYVERNO_VERSION). Keep the two in step: the whole claim that the local demo
    and a real plane enforce the same thing rests on them running the same
    admission controller.

    This was 3.2.6, which ships Kyverno 1.12, and 1.12 rejects every policy in
    this repo:

      unknown field "spec.rules[0].validate.failureAction"

    Per-rule validate.failureAction arrived in 1.13; 1.12 only has the
    policy-level validationFailureAction. terraform validate cannot see this --
    the chart is fetched at apply time and the policies are applied afterwards
    by kubectl -- so it surfaced only against a live cluster.
  EOT
  type        = string
  default     = "3.3.4"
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

variable "external_secrets_enabled" {
  description = <<-EOT
    Install External Secrets in this plane. Required for
    policies/residency-secretstore.yaml: Kyverno resolves every kind named in a
    policy to a real GVR before admitting it, so without the ExternalSecret CRD
    that policy is rejected outright, not merely inert.
  EOT
  type        = bool
  default     = true
}

variable "external_secrets_chart_version" {
  type    = string
  default = "0.10.4"
}

variable "flux_enabled" {
  description = <<-EOT
    Install Flux in this plane to PULL tenants and policies from git.

    This is the sovereignty-relevant half of the GitOps choice. ArgoCD's usual
    model has a central instance dialling into each cluster, which requires the
    control plane to hold admin credentials for every jurisdiction -- and makes
    "can anyone outside the boundary reach an admin credential?" answer yes.
    Flux runs inside the plane and only ever dials out to git.
  EOT
  type        = bool
  default     = true
}

variable "flux_chart_version" {
  type    = string
  default = "2.14.0"
}

variable "git_repo_url" {
  description = "Repository Flux pulls tenants, policies and plane manifests from."
  type        = string
  default     = ""
}

variable "git_revision" {
  type    = string
  default = "main"
}

variable "reconciler_enabled" {
  description = <<-EOT
    Run the in-plane jurisdiction reconciler (see reconciler/). It watches
    Tenant objects that Flux delivered into THIS cluster and projects this
    plane's jurisdiction onto tenant namespaces. One instance per plane; it
    holds no credentials for any other cluster.
  EOT
  type        = bool
  default     = true
}

variable "reconciler_image" {
  description = "Prefer a registry inside this jurisdiction; see DEGRADATION.md on image pulls."
  type        = string
  default     = "ghcr.io/REPLACE-ME/sovereignty-reconciler:v0.2.0"
}

variable "k8s_version" {
  description = <<-EOT
    Kubernetes minor version for this plane's Kapsule cluster. Kapsule carries
    only the last three minors, so run ./infra/preflight.sh and set this from
    what the region actually offers rather than inheriting a default.
  EOT
  type        = string
  default     = "1.36"
}

variable "cni" {
  description = "CNI plugin. preflight.sh prints the list the chosen version offers."
  type        = string
  default     = "cilium"
}

variable "create_registry" {
  description = <<-EOT
    Create a container registry namespace IN THIS REGION for this plane's
    images.

    An image is a component that touches tenant data: it becomes the process
    handling it. Pulling the reconciler from ghcr.io means every pod restart in
    this plane depends on a US-operated registry, which is a cross-border
    dependency the residency policies cannot see and the audit cannot cite.
    DEGRADATION.md puts image pulls on the survival horizon for the same reason.
  EOT
  type        = bool
  default     = true
}

variable "registry_name" {
  description = "Registry namespace name; must be globally unique within Scaleway."
  type        = string
  default     = ""
}

variable "delete_additional_resources" {
  description = "On destroy, let Scaleway delete volumes and load balancers this plane created."
  type        = bool
  default     = false
}

variable "min_nodes" {
  description = "Autoscaler floor for the default pool."
  type        = number
  default     = 1
}

variable "max_nodes" {
  description = <<-EOT
    Autoscaler ceiling for the default pool.

    This is what bounds the bill, not node_count: the pool autoscales, and on
    this plane's first apply the autoscaler added a third node 97 seconds after
    two were created, on an empty cluster. node_count is only where it starts.
  EOT
  type        = number
  default     = 10
}

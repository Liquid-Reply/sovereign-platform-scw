variable "cluster_name" {
  type    = string
  default = "sovereignty-control"
}

variable "region" {
  description = <<-EOT
    Where the control plane itself runs. An auditor will ask, so it is a
    first-class choice rather than a default: the control plane holds desired
    state for every jurisdiction, and in some regimes that is itself regulated.
  EOT
  type        = string
  default     = "fr-par"
}

variable "zone" {
  type    = string
  default = "fr-par-1"
}

variable "argocd_chart_version" {
  type    = string
  default = "7.6.12"
}

variable "cert_manager_chart_version" {
  type    = string
  default = "v1.15.3"
}

variable "git_repo_url" {
  description = "This repository. ArgoCD reconciles crds/, policies/ and tenants/ from it."
  type        = string
  default     = ""
}

variable "git_revision" {
  type    = string
  default = "main"
}

variable "node_type" {
  type    = string
  default = "DEV1-M"
}

variable "node_count" {
  type    = number
  default = 2
}

variable "tags" {
  type    = list(string)
  default = []
}

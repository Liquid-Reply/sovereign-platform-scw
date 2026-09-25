variable "project_id" {
  description = "Scaleway project ID. Set via TF_VAR_project_id or a .tfvars file that is gitignored."
  type        = string
}

variable "cluster_name" {
  type    = string
  default = "sovereignty-control"
}

variable "region" {
  type    = string
  default = "fr-par"
}

variable "zone" {
  type    = string
  default = "fr-par-1"
}

variable "git_repo_url" {
  type    = string
  default = ""
}

variable "node_type" {
  type    = string
  default = "DEV1-M"
}

variable "node_count" {
  type    = number
  default = 2
}

output "jurisdiction" {
  value = module.data_plane.jurisdiction
}

output "region" {
  value = module.data_plane.region
}

output "regulator" {
  value = module.data_plane.regulator
}

output "cluster_id" {
  value = module.data_plane.cluster_id
}

output "namespaces" {
  value = module.data_plane.namespaces
}

output "plane_identity" {
  description = "Diff against planes/<j>/plane-identity.yaml to catch drift between git and reality."
  value       = module.data_plane.plane_identity
}

# Push the reconciler here, then set reconciler_image to this endpoint plus the
# image name and tag. See the README runbook.
output "registry_endpoint" {
  value = module.data_plane.registry_endpoint
}

# `terraform output -raw kubeconfig > /tmp/kubeconfig-PLANE` -- outside the repo.
output "kubeconfig" {
  value     = module.data_plane.kubeconfig
  sensitive = true
}

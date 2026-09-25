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

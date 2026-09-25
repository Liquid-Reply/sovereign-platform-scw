output "cluster_id" {
  value = module.control_plane.cluster_id
}

output "region" {
  value = module.control_plane.region
}

output "reconciler_service_account" {
  value = module.control_plane.reconciler_service_account
}

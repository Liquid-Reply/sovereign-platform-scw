output "cluster_id" {
  value = module.cluster.cluster_id
}

output "region" {
  value = var.region
}

output "argocd_namespace" {
  value = helm_release.argocd.namespace
}

output "reconciler_service_account" {
  description = "The only identity permitted to write jurisdiction labels."
  value       = "system:serviceaccount:${kubernetes_namespace.sovereignty_system.metadata[0].name}:${kubernetes_service_account.reconciler.metadata[0].name}"
}

# Re-exported so the root module can configure the kubernetes/helm providers.
output "host" {
  value     = module.cluster.host
  sensitive = true
}

output "token" {
  value     = module.cluster.token
  sensitive = true
}

output "cluster_ca_certificate" {
  value     = module.cluster.cluster_ca_certificate
  sensitive = true
}

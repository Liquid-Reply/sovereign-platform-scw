output "jurisdiction" {
  value = var.jurisdiction
}

output "region" {
  value = local.here.region
}

output "regulator" {
  value = local.here.regulator
}

output "cluster_id" {
  value = module.cluster.cluster_id
}

output "namespaces" {
  value = module.fleet.namespaces
}

# Paste into planes/<jurisdiction>/plane-identity.yaml, or have the audit CLI
# read it live with --from-cluster. Kept as an output so the committed manifest
# and the real cluster can be diffed.
output "plane_identity" {
  value = kubernetes_config_map.plane_identity.data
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

# Where to push this plane's images so they are pulled from inside the
# jurisdiction. Empty when create_registry is false.
output "registry_endpoint" {
  value = var.create_registry ? scaleway_registry_namespace.plane[0].endpoint : ""
}

output "kubeconfig" {
  value     = module.cluster.kubeconfig
  sensitive = true
}

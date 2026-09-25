output "namespaces" {
  description = "Tenant name -> namespace, with the jurisdiction each was stamped with."
  value = {
    for k, ns in kubernetes_namespace.vcluster : k => {
      namespace    = ns.metadata[0].name
      jurisdiction = var.jurisdiction
    }
  }
}

output "tenant_count" {
  value = length(var.vclusters)
}

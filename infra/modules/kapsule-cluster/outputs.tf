output "cluster_id" {
  value = scaleway_k8s_cluster.main.id
}

output "cluster_name" {
  value = scaleway_k8s_cluster.main.name
}

output "region" {
  value = var.region
}

output "private_network_id" {
  value = scaleway_vpc_private_network.main.id
}

# The length() guards let the first `terraform plan` succeed before the cluster
# exists. Same idiom as the original scaleway-vcluster providers.tf.
output "host" {
  value     = length(scaleway_k8s_cluster.main.kubeconfig) > 0 ? scaleway_k8s_cluster.main.kubeconfig[0].host : ""
  sensitive = true
}

output "token" {
  value     = length(scaleway_k8s_cluster.main.kubeconfig) > 0 ? scaleway_k8s_cluster.main.kubeconfig[0].token : ""
  sensitive = true
}

output "cluster_ca_certificate" {
  description = "Base64-encoded, as Scaleway returns it. Callers must base64decode()."
  value       = length(scaleway_k8s_cluster.main.kubeconfig) > 0 ? scaleway_k8s_cluster.main.kubeconfig[0].cluster_ca_certificate : ""
  sensitive   = true
}

# Depend on this to order Kubernetes-level resources after the nodes exist.
output "ready" {
  value = scaleway_k8s_pool.main.id
}

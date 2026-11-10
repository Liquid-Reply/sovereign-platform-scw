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

# The full kubeconfig, for driving kubectl at this plane by hand.
#
# This is a cluster-admin credential. It is already in Terraform state (so are
# host, token and the CA), which is one of the reasons each plane's state
# belongs in a bucket in its own jurisdiction -- see the README. Write it to a
# file outside the repo and delete it when done.
output "kubeconfig" {
  value     = length(scaleway_k8s_cluster.main.kubeconfig) > 0 ? scaleway_k8s_cluster.main.kubeconfig[0].config_file : ""
  sensitive = true
}

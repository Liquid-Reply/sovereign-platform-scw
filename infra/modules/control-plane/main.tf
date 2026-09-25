# The control plane holds desired state and reconciles it outward.
#
# One-way arrows: data planes dial OUT to this cluster over mTLS. Nothing here
# opens a connection into a data plane, and no data-plane API server is
# reachable from here. That property is what makes auditor question 3
# answerable, and it is the reason the data planes keep serving traffic when
# this cluster is gone (see DEGRADATION.md).

module "cluster" {
  source = "../kapsule-cluster"

  cluster_name = var.cluster_name
  region       = var.region
  zone         = var.zone
  node_type    = var.node_type
  node_count   = var.node_count
  tags         = concat(["sovereignty", "control-plane"], var.tags)
}

resource "helm_release" "cert_manager" {
  name             = "cert-manager"
  namespace        = "cert-manager"
  create_namespace = true
  repository       = "https://charts.jetstack.io"
  chart            = "cert-manager"
  version          = var.cert_manager_chart_version

  set {
    name  = "crds.enabled"
    value = "true"
  }

  wait    = true
  timeout = 600

  depends_on = [module.cluster]
}

resource "helm_release" "argocd" {
  name             = "argocd"
  namespace        = "argocd"
  create_namespace = true
  repository       = "https://argoproj.github.io/argo-helm"
  chart            = "argo-cd"
  version          = var.argocd_chart_version

  wait    = true
  timeout = 900

  depends_on = [module.cluster]
}

# Namespace for the reconciler that projects Tenant.spec.jurisdiction onto
# data-plane namespace labels. The reconciler itself is not built in v0 --
# see README "What is not built yet". The ServiceAccount exists now because
# policies/residency-label-integrity.yaml names it as the only identity
# permitted to write the jurisdiction label.
resource "kubernetes_namespace" "sovereignty_system" {
  metadata {
    name = "sovereignty-system"
    labels = {
      "app.kubernetes.io/part-of" = "sovereignty"
    }
  }

  depends_on = [module.cluster]
}

resource "kubernetes_service_account" "reconciler" {
  metadata {
    name      = "sovereignty-reconciler"
    namespace = kubernetes_namespace.sovereignty_system.metadata[0].name
  }
}

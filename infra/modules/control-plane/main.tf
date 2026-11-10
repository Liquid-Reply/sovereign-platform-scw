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

# ArgoCD here manages CONTROL-PLANE-LOCAL resources only.
#
# Do not register data-plane clusters with it. ArgoCD's normal model is to dial
# into each managed cluster, which means storing an admin credential per
# jurisdiction on this one cluster -- and that makes auditor question 3 ("can
# anyone outside the boundary reach an admin credential?") answer yes for every
# jurisdiction at once.
#
# Data planes pull their own state with Flux instead
# (infra/modules/data-plane, flux_enabled). If you add a cluster Secret to the
# argocd namespace, you have given up the one-way-arrow property and the
# degradation horizon that depends on it.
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

# The control plane holds Tenant objects and the CRD; it does NOT run the
# reconciler. That runs inside each data plane (infra/modules/data-plane), so
# no credential for a data plane is ever stored here.
#
# This namespace exists so the control plane can host its own sovereignty
# components (the Tenant CRD, and later a validating webhook).
resource "kubernetes_namespace" "sovereignty_system" {
  metadata {
    name = "sovereignty-system"
    labels = {
      "app.kubernetes.io/part-of" = "sovereignty"
    }
  }

  depends_on = [module.cluster]
}



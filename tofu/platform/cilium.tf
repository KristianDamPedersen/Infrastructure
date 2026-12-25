# Installs Cilium once, so the nodes go Ready and Flux can start.
# After that Flux's HelmRelease adopts this release and owns subsequent upgrades.
resource "helm_release" "cilium" {
  name       = "cilium"
  namespace  = "kube-system"
  repository = "oci://quay.io/cilium/charts"
  chart      = "cilium"
  version    = "1.20.6"
  values     = [file("${path.module}/../../flux/infra/controllers/cilium/values.yaml")]
  wait       = true # until Cilium is ready and the nodes with it

  lifecycle {
    ignore_changes = all
  }

}

# Installs the Flux Operator and the FluxInstance from Git, once if they're missing.
# From there Flux owns both. Bump `revision` to run the bootstrap again.
module "flux_operator_bootstrap" {
  source  = "controlplaneio-fluxcd/flux-operator-bootstrap/kubernetes"
  version = "0.11.0"

  revision = 1

  gitops_resources = {
    instance_yaml = file("${path.module}/../../flux/clusters/home/flux-system/flux-instance.yaml")
    operator_chart = {
      version     = "0.65.0"
      values_yaml = file("${path.module}/../../flux/clusters/home/flux-system/flux-operator-values.yaml")
    }
  }

  # Applied on every run and kept out of state. Exists before the FluxInstance syncs.
  managed_resources = {
    secrets_yaml = <<-YAML
      apiVersion: v1
      kind: Secret
      metadata:
        name: sops-age
        namespace: flux-system
      type: Opaque
      stringData:
        age.agekey: ${var.flux_age_key}
    YAML
  }

  # The bootstrap Job is an ordinary pod and needs a CNI.
  depends_on = [helm_release.cilium]
}

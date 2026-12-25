# The cluster's API through node-1's subnet route. The certificates come
# base64-encoded as in a kubeconfig.
provider "helm" {
  kubernetes = {
    host                   = local.kube.kube_host
    cluster_ca_certificate = base64decode(local.kube.kube_ca_certificate)
    client_certificate     = base64decode(local.kube.kube_client_certificate)
    client_key             = base64decode(local.kube.kube_client_key)
  }
}

provider "kubernetes" {
  host                   = local.kube.kube_host
  cluster_ca_certificate = base64decode(local.kube.kube_ca_certificate)
  client_certificate     = base64decode(local.kube.kube_client_certificate)
  client_key             = base64decode(local.kube.kube_client_key)
}

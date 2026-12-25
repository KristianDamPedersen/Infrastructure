# Signs in with the CI client certificate (.incus/client.crt and the client.key) and
# trusts only node-1s pinned certificate (.incus/servercerts/node-1.crt).
# CI writes those files; nothing is generated or accepted automatically.
provider "incus" {
  config_dir                   = "${path.module}/.incus"
  generate_client_certificates = false
  accept_remote_certificate    = false
  default_remote               = "node-1"

  remote {
    name     = "node-1"
    address  = "https://100.83.136.90:8443"
    protocol = "incus"
  }
}

provider "talos" {}

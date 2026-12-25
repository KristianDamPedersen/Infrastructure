locals {
  cluster_name       = "homelab"
  kubernetes_version = "1.37.1" # What Talos v1.14.9 ships
  # The config contract follows the installed minor version: v1.14.9 -> 1.14.
  talos_contract = regex("^v[0-9]+\\.[0-9]+", local.talos_version)

  # One control plane for now: It bootstraps etcd and serves the API.
  bootstrap_node   = local.nodes["talos-cp-1"].ip
  cluster_endpoint = "https://${local.bootstrap_node}:6443"
}

# The cluster's CA and keys. Lives only in this root's encrypted state.
resource "talos_machine_secrets" "this" {
  talos_version = local.talos_contract
}

# The installer image for our schematic (ghcr.io/siderolabs/installer isn't published for 1.14 as of 25/12/2026)
data "talos_image_factory_urls" "this" {
  talos_version = local.talos_version
  schematic_id  = talos_image_factory_schematic.this.id
  platform      = "metal"
}

data "talos_machine_configuration" "node" {
  for_each = local.nodes

  cluster_name       = local.cluster_name
  cluster_endpoint   = local.cluster_endpoint
  machine_type       = each.value.role
  machine_secrets    = talos_machine_secrets.this.machine_secrets
  talos_version      = local.talos_contract
  kubernetes_version = local.kubernetes_version

  config_patches = concat(
    [templatefile("${path.module}/patches/common.yaml.tftpl", {
      hostname        = each.key
      ip              = each.value.ip
      interface       = "enp5s0" # from talosctl get links --insecure
      installer_image = data.talos_image_factory_urls.this.urls.installer
    })],
    each.value.role == "controlplane" ? [file("${path.module}/patches/controlplane.yaml")] : [],
    each.value.longhorn_gb > 0 ? [file("${path.module}/patches/longhorn.yaml")] : [],
  )
}

# Applied first in maintenance mode (insecure), later with the cluster's certificates.
# The provider tries both, so one `node` value covers the whole lifecycle.
resource "talos_machine_configuration_apply" "node" {
  for_each                    = local.nodes
  client_configuration        = talos_machine_secrets.this.client_configuration
  machine_configuration_input = data.talos_machine_configuration.node[each.key].machine_configuration
  node                        = each.value.ip

  depends_on = [incus_instance.node]
}

# Starts etcd on the control plane. Runs once; it retries until the node is back from its install reboot.
resource "talos_machine_bootstrap" "this" {
  client_configuration = talos_machine_secrets.this.client_configuration
  node                 = local.bootstrap_node

  depends_on = [talos_machine_configuration_apply.node]
}

# An admin kubeconfig, renewed when it's within 30 days of expiry and cluster applies.
resource "talos_cluster_kubeconfig" "this" {
  client_configuration = talos_machine_secrets.this.client_configuration
  node                 = local.bootstrap_node

  depends_on = [talos_machine_bootstrap.this]
}

data "talos_client_configuration" "this" {
  cluster_name         = local.cluster_name
  client_configuration = talos_machine_secrets.this.client_configuration
  endpoints            = [local.bootstrap_node]
  nodes                = [for node in local.nodes : node.ip]
}

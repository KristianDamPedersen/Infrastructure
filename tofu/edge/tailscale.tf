locals {
  # Tags used in the policy, and on devices.
  tag_ci   = "tag:ci"
  tag_node = "tag:node"
  tag_tofu = "tag:tofu" # carried by the OpenTofu credential, so it can apply the tags it owns
}

data "tailscale_device" "node_1" {
  hostname = "node-1"
}

# Tagged devices belong to the tailnet rather than a user, and their keys never expire.
resource "tailscale_device_tags" "node_1" {
  device_id = data.tailscale_device.node_1.node_id
  tags      = [local.tag_node]

  # The tag must exist in the policy, with an owner the credential acts as, first.
  depends_on = [tailscale_acl.this]
}

# The tailnet policy. Edit it here, never in the admin console:
# A console edit is reverted by the next apply.
resource "tailscale_acl" "this" {
  acl = jsonencode({
    hosts = {
      node-1     = "100.83.136.90"
      talos-cp-1 = "10.30.0.10"
      talos-w-1  = "10.30.0.11"
    }

    grants = [
      # Only the owner reaches everything.
      {
        src = ["kristiandampedersen@github"]
        dst = ["*"]
        ip  = ["*"]
      },
      # GitHub Actions runners reach only the Incus API on node-1, and the Talos
      # and Kubernetes APIs on the lab VMs, through node-1's subnet route.
      {
        src = [local.tag_ci]
        dst = ["node-1"]
        ip  = ["tcp:8443"]
      },
      {
        src = [local.tag_ci]
        dst = ["talos-cp-1", "talos-w-1"]
        ip  = ["tcp:50000", "tcp:6443"]
      },
    ]

    ssh = [
      {
        action = "check"
        src    = ["autogroup:member"]
        dst    = ["autogroup:self"]
        users  = ["autogroup:nonroot", "root"]
      },
    ]

    autoApprovers = {
      routes = {
        # node-1's lab network. Your account approves it until node-1 is tagged (step B).
        "10.30.0.0/24" = [local.tag_node]
      }
    }

    tagOwners = {
      (local.tag_ci)   = ["autogroup:admin"]
      (local.tag_tofu) = ["autogroup:admin"]
      (local.tag_node) = ["autogroup:admin", local.tag_tofu]
    }

    tests = [
      # CI reaches the Incus API, Talos API and Kubernetes API on node-1, and nothing else there.
      {
        src    = local.tag_ci
        accept = ["node-1:8443", "talos-cp-1:50000", "talos-cp-1:6443", "talos-w-1:50000"]
        deny   = ["node-1:22", "talos-cp-1:22", "talos-w-1:22"]
      },
      # Admin keeps SSH and the Incus API on node-1.
      {
        src    = "kristiandampedersen@github"
        accept = ["node-1:22", "node-1:8443"]
      },
    ]
  })
}

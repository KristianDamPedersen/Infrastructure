locals {
  # Tags used in the policy
  tag_ci   = "tag:ci"
  tag_node = "tag:node"
}

data "tailscale_device" "node_1" {
  hostname = "node-1"
}

# Tagged devices belong to the tailnet rather than a user, and their key never expire.
resource "tailscale_device_tags" "node_1" {
  device_id = data.tailscale_device.node_1.node_id
  tags      = [local.tag_node]
}

# The tailnet policy. Edit it here, never in the admin console:
# A console edit is reverted by the next apply.
resource "tailscale_acl" "this" {
  acl = jsonencode({
    hosts = {
      node-1 = "100.83.136.90"
    }

    grants = [
      # Only the owner reaches everything.
      {
        src = ["kristiandampedersen@github"]
        dst = ["*"]
        ip  = ["*"]
      },
      # GitHub Actions runners reach only the Incus API on node-1.
      {
        src = [local.tag_ci]
        dst = ["node-1"]
        ip  = ["tcp:8443"]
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
        "10.30.0.0/24" = [local.tag_node, "kristiandampedersen@github"]
      }
    }

    tagOwners = {
      (local.tag_ci)   = ["autogroup:admin"]
      (local.tag_node) = ["autogroup:admin"]
    }

    tests = [
      # CI reaches the Incus API on node-1, and nothing else there.
      {
        src    = local.tag_ci
        accept = ["node-1:8443"]
        deny   = ["node-1:22"]
      },
      # Admin keeps SSH and the Incus API on node-1.
      {
        src    = "kristiandampedersen@github"
        accept = ["node-1:22", "node-1:8443"]
      },
    ]
  })
}

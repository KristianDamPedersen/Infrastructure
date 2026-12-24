# The tailnet policy. Edit it here, never in the admin console:
# A console edit is reverted by the next apply.
import {
  to = tailscale_acl.this
  id = "acl" # The ID doesn't matter for this resource.
}

resource "tailscale_acl" "this" {
  acl = jsonencode({
    hosts = {
      node-1 = "100.83.136.90"
    }

    grants = [
      # Every device except CI keeps unrestricted access.
      {
        src = [
          "autogroup:member",
          "tag:k8s-operator",
          "tag:k8s",
          "tag:dexclock17-a",
          "tag:dexclock17-b",
          "tag:dexclock17-controller",
        ]
        dst = ["*"]
        ip  = ["*"]
      },
      {
        src = ["kristiandampedersen@github"]
        dst = ["tag:k8s"]
        ip  = ["443", "80"]
      },
      # GitHub Actions runners reach only the Incus API on node-1.
      {
        src = ["tag:ci"]
        dst = ["node-1"]
        ip  = ["tcp:8443"]
      }
    ]

    ssh = [
      {
        action = "check"
        src    = ["autogroup:member"]
        dst    = ["autogroup:self"]
        users  = ["autogroup:nonroot", "root"]
      },
    ]

    nodeAttrs = [
      {
        target = ["autogroup:member"]
        attr   = ["funnel"]
      },
    ]

    autoApprovers = {
      routes = {
        "10.77.0.0/24"  = ["kristiandampedersen@github"]
        "10.87.17.0/24" = ["tag:dexclock17-a"]
        "10.87.18.0/24" = ["tag:dexclock17-b"]
      }
    }

    tagOwners = {
      "tag:k8s-operator"          = []
      "tag:k8s"                   = ["tag:k8s-operator"]
      "tag:dexclock17-a"          = ["autogroup:admin", "tag:dexclock17-controller"]
      "tag:dexclock17-b"          = ["autogroup:admin", "tag:dexclock17-controller"]
      "tag:dexclock17-controller" = ["autogroup:admin"]
      "tag:ci"                    = ["autogroup:admin"]
    }

    tests = [
      # CI reaches the Incus API on node-1, and nothing else there.
      {
        src    = "tag:ci"
        accept = ["node-1:8443"]
        deny   = ["node-1:22"]
      },
      # The owner keeps SSH and the Incus API on node-1
      {
        src    = "kristiandampedersen@github"
        accept = ["node-1:22", "node-1:8443"]
      },
    ]
  })
}

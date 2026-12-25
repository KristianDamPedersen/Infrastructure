# Longhorn's disk, only on nodes that have one. Thin on ZFS: it reserves nothing.
resource "incus_storage_volume" "longhorn" {
  for_each     = { for name, node in local.nodes : name => node if node.longhorn_gb > 0 }
  name         = "${each.key}-longhorn"
  pool         = data.incus_storage_pool.local.name
  content_type = "block"
  config = {
    size = "${each.value.longhorn_gb}GiB"
  }

  lifecycle {
    prevent_destroy = true
  }
}

# Empty VMs that boot the Talos ISO. Never set `image` on these: it forces a replacement.
resource "incus_instance" "node" {
  for_each = local.nodes
  name     = each.key
  type     = "virtual-machine"

  config = {
    "limits.cpu"                 = tostring(each.value.cpu)
    "limits.memory"              = each.value.memory
    "security.secureboot"        = "false" # The metal ISO isn't a Secure Boot image
    "security.protection.delete" = "true"  # Incus itself refuses to delete the VM
  }

  # The root disk boots first (higher priority). Empty, it falls through to the ISO;
  # after Talos installs, it boots Talos without the ISO being removed.
  device {
    name = "root"
    type = "disk"
    properties = {
      path            = "/"
      pool            = data.incus_storage_pool.local.name
      size            = "${each.value.root_gb}GiB"
      "boot.priority" = "20"
    }
  }

  device {
    name = "talos-iso"
    type = "disk"
    properties = {
      pool            = data.incus_storage_pool.local.name
      source          = incus_storage_volume.talos_iso.name
      "boot.priority" = "10"
    }
  }

  # A fixed DHCP lease on labbr0. A full override of the profile's eth0.
  device {
    name = "eth0"
    type = "nic"
    properties = {
      network        = data.incus_network.lab.name
      "ipv4.address" = each.value.ip
    }
  }

  # Shows up in Talos with serial "incus_longhorn"
  dynamic "device" {
    for_each = each.value.longhorn_gb > 0 ? [1] : []
    content {
      name = "longhorn"
      type = "disk"
      properties = {
        pool   = data.incus_storage_pool.local.name
        source = incus_storage_volume.longhorn[each.key].name
      }
    }
  }

  lifecycle {
    prevent_destroy = true
  }
}

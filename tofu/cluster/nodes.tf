locals {
  talos_version = trimspace(file("${path.module}/talos-version.txt"))

  # The desired VMs
  nodes = {
    talos-cp-1 = {
      role        = "controlplane",
      cpu         = 2,
      memory      = "2048MiB",
      root_gb     = 15,
      ip          = "10.30.0.10",
      longhorn_gb = 0
    }
    talos-w-1 = {
      role        = "worker",
      cpu         = 4, memory = "8704MiB",
      root_gb     = 30,
      ip          = "10.30.0.11",
      longhorn_gb = 320
    }
  }
}

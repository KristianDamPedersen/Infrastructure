# The Incus objects the VMs use, created by node-1's preseed and bootstrap
data "incus_network" "lab" {
  name = "labbr0"
}

data "incus_storage_pool" "local" {
  name = "local"
}

data "incus_profile" "default" {
  name = "default"
}

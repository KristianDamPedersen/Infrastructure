locals {
  region = "europe-2" # Frankfurt
}

resource "upcloud_managed_object_storage" "this" {
  name              = "homelab"
  region            = local.region
  configured_status = "started"

  network {
    family = "IPv4"
    name   = "public"
    type   = "public"
  }
}

# Where tofu/terrakube keeps its state (s3 backend), and the break-glass copy of the others.
resource "upcloud_managed_object_storage_bucket" "tofu_state" {
  service_uuid = upcloud_managed_object_storage.this.id
  name         = "tofu-state"
}

# Where Terrakube keeps the state of the edge and cluster workspaces.
resource "upcloud_managed_object_storage_bucket" "terrakube" {
  service_uuid = upcloud_managed_object_storage.this.id
  name         = "terrakube"
}

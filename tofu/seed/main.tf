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

# Where the edge and cluster roots keep their state (s3 backend).
resource "upcloud_managed_object_storage_bucket" "tofu_state" {
  service_uuid = upcloud_managed_object_storage.this.id
  name         = "tofu-state"
}

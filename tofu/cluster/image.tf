# The schematic's ID is a hash of its content; it names the ISO volume here and
# picks the installer image in 7.3.
resource "talos_image_factory_schematic" "this" {
  schematic = file("${path.module}/schematic.yaml")
}

# The Talos ISO, downloaded and checked by CI before tofu runs: the Incus provider
# can't fetch URLs. A new version or schematic gives a new name, which replaces the 
# volume; create_before_destroy attaches the new one before the old one goes.
resource "incus_storage_volume" "talos_iso" {
  name        = "talos-${local.talos_version}-${substr(talos_image_factory_schematic.this.id, 0, 12)}"
  pool        = data.incus_storage_pool.local.name
  source_file = "${path.module}/talos.iso"

  lifecycle {
    create_before_destroy = true
  }
}

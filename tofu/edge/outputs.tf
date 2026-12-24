# Set these at Hostinger by hand.
output "name_servers" {
  value = cloudflare_zone.this.name_servers
}

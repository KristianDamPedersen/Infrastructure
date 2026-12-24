locals {
  domain     = "kristianpedersen.dk"
  home_ip    = "5.103.110.88"
  account_id = "7c7cf55ff7283904d0178de5042d3472"
}

resource "cloudflare_zone" "this" {
  account = {
    id = local.account_id
  }
  name = local.domain
  type = "full"
}

# DNS only: The proxy stays off on every record (decision log, "Public ingress").
resource "cloudflare_dns_record" "apex" {
  zone_id = cloudflare_zone.this.id
  name    = local.domain
  type    = "A"
  content = local.home_ip
  ttl     = 1 # automatic
  proxied = false
}

resource "cloudflare_dns_record" "wildcard" {
  zone_id = cloudflare_zone.this.id
  name    = "*.${local.domain}"
  type    = "A"
  content = local.home_ip
  ttl     = 1
  proxied = false
}

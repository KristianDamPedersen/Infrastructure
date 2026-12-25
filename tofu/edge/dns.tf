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

# Internal services: A private address, reachable only over the tailnet.
resource "cloudflare_dns_record" "internal_wildcard" {
  zone_id = cloudflare_zone.this.id
  name    = "*.int.${local.domain}"
  type    = "A"
  content = "10.30.0.201" # Internal Gateway's LoadBalancer IP
  ttl     = 1
  proxied = false
}

# cert-manager's token for DNS-01: DNS edit and zone read on this zone only.
data "cloudflare_account_api_token_permission_groups_list" "dns_write" {
  account_id = local.account_id
  name       = "DNS%20Write" # the API filter is URL encoded
  scope      = "com.cloudflare.api.account.zone"
}

# cert-manager finds the zone by name first, which needs Zone Read.
data "cloudflare_account_api_token_permission_groups_list" "zone_read" {
  account_id = local.account_id
  name       = "Zone%20Read" # The API filter is URL encoded.
  scope      = "com.cloudflare.api.account.zone"
}

resource "cloudflare_account_token" "cert_manager" {
  account_id = local.account_id
  name       = "cert-manager-token"
  policies = [{
    effect = "allow"
    permission_groups = [
      { id = data.cloudflare_account_api_token_permission_groups_list.dns_write.result[0].id },
      { id = data.cloudflare_account_api_token_permission_groups_list.zone_read.result[0].id }
    ]
    resources = jsonencode({
      "com.cloudflare.api.account.zone.${cloudflare_zone.this.id}" = "*"
    })

  }]
}

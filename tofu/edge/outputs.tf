# Set these at Hostinger by hand.
output "name_servers" {
  value = cloudflare_zone.this.name_servers
}

output "bucket_access_key_ids" {
  value = { for k, v in upcloud_managed_object_storage_user_access_key.bucket : k => v.access_key_id }
}

output "bucket_secret_access_keys" {
  value     = { for k, v in upcloud_managed_object_storage_user_access_key.bucket : k => v.secret_access_key }
  sensitive = true
}

output "cert_manager_token" {
  value     = cloudflare_account_token.cert_manager.value
  sensitive = true
}

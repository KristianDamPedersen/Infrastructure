output "s3_endpoint" {
  value = "https://${local.s3_endpoint}"
}

output "access_key_ids" {
  value = { for k, v in upcloud_managed_object_storage_user_access_key.bucket : k => v.access_key_id }
}

output "secret_access_keys" {
  value     = { for k, v in upcloud_managed_object_storage_user_access_key.bucket : k => v.secret_access_key }
  sensitive = true
}

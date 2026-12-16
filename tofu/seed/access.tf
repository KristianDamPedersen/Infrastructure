# One user per bucket, each only allowed to touch its own bucket.
locals {
  bucket_users = {
    tofu-state = upcloud_managed_object_storage_bucket.tofu_state.name
    terrakube  = upcloud_managed_object_storage_bucket.terrakube.name
  }
}

resource "upcloud_managed_object_storage_policy" "bucket" {
  for_each = local.bucket_users

  service_uuid = upcloud_managed_object_storage.this.id
  name         = "${each.key}-bucket"
  description  = "Full access to the ${each.value} bucket only"
  document = urlencode(jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["s3:*"]
      Resource = ["arn:aws:s3:::${each.value}", "arn:aws:s3:::${each.value}/*"]
    }]
  }))
}

resource "upcloud_managed_object_storage_user" "bucket" {
  for_each = local.bucket_users

  service_uuid = upcloud_managed_object_storage.this.id
  username     = each.key
}

resource "upcloud_managed_object_storage_user_policy" "bucket" {
  for_each = local.bucket_users

  service_uuid = upcloud_managed_object_storage.this.id
  username     = upcloud_managed_object_storage_user.bucket[each.key].username
  name         = upcloud_managed_object_storage_policy.bucket[each.key].name
}

resource "upcloud_managed_object_storage_user_access_key" "bucket" {
  for_each = local.bucket_users

  service_uuid = upcloud_managed_object_storage.this.id
  username     = upcloud_managed_object_storage_user.bucket[each.key].username
  status       = "Active""
}

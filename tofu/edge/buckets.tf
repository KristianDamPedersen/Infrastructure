locals {
  # The Object Storage service belongs to tofu/seed; edge only adds buckets to it.
  object_storage_uuid = "122a45b5-a2ab-4957-bb25-434a7d8d3248"

  # Bucket name => what writes to it
  buckets = {
    pg-backups    = "CloudNativePG base backups and WAL"
    immich-restic = "VolSync restic repository for the Immich library"
  }
}

resource "upcloud_managed_object_storage_bucket" "this" {
  for_each = local.buckets

  service_uuid = local.object_storage_uuid
  name         = each.key
}

# One user per bucket, each only allowed to touch its own bucket.
resource "upcloud_managed_object_storage_policy" "bucket" {
  for_each = local.buckets

  service_uuid = local.object_storage_uuid
  name         = "${each.key}-bucket"
  description  = "Full access to the ${each.key} bucket only"
  document = urlencode(jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["s3:*"]
      Resource = ["arn:aws:s3:::${each.key}", "arn:aws:s3:::${each.key}/*"]
    }]
  }))
}

resource "upcloud_managed_object_storage_user" "bucket" {
  for_each = local.buckets

  service_uuid = local.object_storage_uuid
  username     = each.key
}

resource "upcloud_managed_object_storage_user_policy" "bucket" {
  for_each = local.buckets

  service_uuid = local.object_storage_uuid
  username     = upcloud_managed_object_storage_user.bucket[each.key].username
  name         = upcloud_managed_object_storage_policy.bucket[each.key].name
}

resource "upcloud_managed_object_storage_user_access_key" "bucket" {
  for_each = local.buckets

  service_uuid = local.object_storage_uuid
  username     = upcloud_managed_object_storage_user.bucket[each.key].username
  status       = "Active"
}

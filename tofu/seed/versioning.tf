# UpCloud's provider can't turn on versioning, but the S3 API can. The aws provider
# talks to UpCloud's S3 endpoint, logged in as the tofu-state user.
locals {
  s3_endpoint = one([
    for e in upcloud_managed_object_storage.this.endpoint : e.domain_name
    if e.type == "public" && e.mode == "api"
  ])
}

provider "aws" {
  region     = local.region # UpCloud ignores it
  access_key = upcloud_managed_object_storage_user_access_key.bucket["tofu-state"].access_key_id
  secret_key = upcloud_managed_object_storage_user_access_key.bucket["tofu-state"].secret_access_key

  endpoints {
    s3 = "https://${local.s3_endpoint}"
  }

  # It isn't AWS: skip everything that would call AWS's own APIs.
  skip_credentials_validation = true
  skip_requesting_account_id  = true
  skip_metadata_api_check     = true
  skip_region_validation      = true
  s3_use_path_style           = true
}

# Keeps old versions of every state file, so a broken state can be restored.
resource "aws_s3_bucket_versioning" "tofu_state" {
  bucket = upcloud_managed_object_storage_bucket.tofu_state.name

  # The key only gets access to the bucket once its policy attached.
  depends_on = [upcloud_managed_object_storage_user_policy.bucket]

  versioning_configuration {
    status = "Enabled"
  }
}

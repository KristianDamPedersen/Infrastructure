terraform {
  required_version = ">= 1.10"

  required_providers {
    incus = {
      source  = "lxc/incus"
      version = "~> 1.2"
    }

    talos = {
      source  = "siderolabs/talos"
      version = "~> 0.12.0"
    }
  }

  # State lives in the tofu-state bucket on UpCloud.
  # Key comes from AWS_ACCESS_KEY_ID and AWS_SECRET_ACCESS_KEY.
  backend "s3" {
    bucket = "tofu-state"
    key    = "cluster/terraform.tfstate"
    region = "europe-2" # UpCloud ignores it, but the backend requires one.

    endpoints = {
      s3 = "https://592ra.upcloudobjects.com"
    }

    use_path_style = true
    use_lockfile   = true

    # We are not on AWS so we skip everything that calls through AWS' apis.
    skip_credentials_validation = true
    skip_region_validation      = true
    skip_requesting_account_id  = true
    skip_metadata_api_check     = true
  }

  encryption {
    key_provider "pbkdf2" "passphrase" {
      passphrase = var.state_passphrase
    }

    method "aes_gcm" "default" {
      keys = key_provider.pbkdf2.passphrase
    }

    state {
      method   = method.aes_gcm.default
      enforced = true
    }

    plan {
      method   = method.aes_gcm.default
      enforced = true
    }
  }
}

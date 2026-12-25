terraform {
  required_version = ">= 1.10"

  required_providers {
    helm = {
      source  = "hashicorp/helm"
      version = "~> 3.3"
    }
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = "~> 3.6"
    }
  }

  # State lives in the tofu-state bucket on UpCloud.
  # Key comes from AWS_ACCESS_KEY_ID and AWS_SECRET_ACCESS_KEY.
  backend "s3" {
    bucket = "tofu-state"
    key    = "platform/terraform.tfstate"
    region = "europe-2" # UpCloud ignores it, but the backend requires one.

    endpoints = {
      s3 = "https://592ra.upcloudobjects.com"
    }

    use_path_style = true
    use_lockfile   = true

    skip_credentials_validation = true
    skip_region_validation      = true
    skip_requesting_account_id  = true
    skip_metadata_api_check     = true
  }

  encryption {
    # This root's own state and plans.
    key_provider "pbkdf2" "passphrase" {
      passphrase = var.state_passphrase
    }

    method "aes_gcm" "default" {
      keys = key_provider.pbkdf2.passphrase
    }

    key_provider "pbkdf2" "cluster" {
      passphrase               = var.cluster_state_passphrase
      encrypted_metadata_alias = "key_provider.pbkdf2.passphrase"
    }

    method "aes_gcm" "cluster" {
      keys = key_provider.pbkdf2.cluster
    }

    state {
      method   = method.aes_gcm.default
      enforced = true
    }

    plan {
      method   = method.aes_gcm.default
      enforced = true
    }

    remote_state_data_sources {
      remote_state_data_source "cluster" { # the data source's name, not its full address
        method = method.aes_gcm.cluster
      }
    }
  }
}

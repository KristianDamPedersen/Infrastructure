# cluster's outputs: the Kubernetes endpoint and admin credentials.
data "terraform_remote_state" "cluster" {
  backend = "s3"
  config = {
    bucket         = "tofu-state"
    key            = "cluster/terraform.tfstate"
    region         = "europe-2"
    endpoints      = { s3 = "https://592ra.upcloudobjects.com" }
    use_path_style = true

    skip_credentials_validation = true
    skip_region_validation      = true
    skip_requesting_account_id  = true
    skip_metadata_api_check     = true
  }
}

locals {
  kube = data.terraform_remote_state.cluster.outputs
}

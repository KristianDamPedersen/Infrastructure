# Reads the API token from CLOUDFLARE_API_TOKEN
provider "cloudflare" {}

# Reads the API token from UPCLOUD_TOKEN
provider "upcloud" {}

# In CI: workload identity federation from TAILSCALE_OAUTH_CLIENT_ID and TAILSCALE_AUDIENCE.
provider "tailscale" {}

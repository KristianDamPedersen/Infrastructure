{
  flake.nixosModules.tailscale =
    {
      config,
      ...
    }:
    {
      sops.secrets.tailscale-auth-key = { };

      services.tailscale = {
        enable = true;

        # Only used on first login, replaced by OAuth at once.
        authKeyFile = config.sops.secrets.tailscale-auth-key.path;

        # Opens UDP 41641 so peers connect directly instead of via a relay.
        openFirewall = true;
      };
    };
}

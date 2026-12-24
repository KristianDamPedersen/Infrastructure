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

      # The module runs `tailscale set` only when tailscaled starts, as a one-shot
      # that ends inactive. A live switch then never applies new extraSetFlags.
      # Staying active makes a switch restart it whenever its flags change, and
      # multi-user.target makes a switch start it when it isn't running.
      systemd.services.tailscaled-set = {
        serviceConfig.RemainAfterExit = true;
        wantedBy = [ "multi-user.target" ];
      };
    };
}

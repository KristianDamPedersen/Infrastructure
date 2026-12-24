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

        # Only read when node-1 registers from scratch (a reinstall). Once registered,
        # tailscaled keeps its own node key, and tagged nodes never expire.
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

{
  flake.nixosModules.incus = { ... }: {
    virtualisation.incus = {
      enable = true;

      # Applied on every switch: Creates or updates, never deletes.
      # Turning node-1 into a 1 member cluster is a one-time manual step.
      preseed = {
        config."core.https_address" = "100.83.136.90:8443"; # node-1's tailnet ip.

        storage_pools = [
          {
            name = "local";
            driver = "zfs";
            config.source = "tank/incus"; # empty dataset made by disko.
          }
        ];

        networks = [
          {
            name = "labbr0";
            type = "bridge";
            config = {
              "ipv4.address" = "10.30.0.1/24"; # node-1 is the lab's gateway
              "ipv4.nat" = "true"; # VMs reach the internet through node-1
              "ipv6.address" = "none";
            };
          }
        ];

        profiles = [
          {
            name = "default";
            devices = {
              root = {
                type = "disk";
                path = "/";
                pool = "local";
              };

              eth0 = {
                type = "nic";
                name = "eth0";
                network = "labbr0";
              };
            };
          }
        ];
      };
    };

    # let incus listen on the tailnet IP even before tailscale0 is up at boot.
    boot.kernel.sysctl."net.ipv4.ip_nonlocal_bind" = 1;

    # Incus API only over Tailscale
    networking.firewall.interfaces.tailscale0.allowedTCPPorts = [ 8443 ];

    # VMs on labbr0 need DHCP and DNS from Incus's dnsmasq on the host
    networking.firewall.interfaces.labbr0 = {
      allowedUDPPorts = [
        53
        67
      ];
      allowedTCPPorts = [ 53 ];
    };
  };
}

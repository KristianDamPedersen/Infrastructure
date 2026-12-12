{
  flake.nixosModules.incus = { ... }: {
    virtualisation.incus = {
      enable = true;

      # Applied on every switch: creates or updates, never deletes.
      # Only cluster-wide settings belong here. The storage pool's `source` is
      # member-specific, so the pool is created once by hand when bootstrapping:
      #   incus storage create local zfs source=tank/incus
      #   incus cluster enable node-1
      preseed = {
        config."core.https_address" = "100.83.136.90:8443"; # node-1's tailnet ip.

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

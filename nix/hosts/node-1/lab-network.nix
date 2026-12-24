{ ... }:
{
  flake.nixosModules.node1Configuration = {
    # Public ingress and isolation for the lab network (labbr0, 10.30.0.0/24).
    # Its own table, so it never touches the rules Incus, Tailscale or the
    # NixOS firewall write. Tested in spike 1.
    networking.nftables.tables.lab = {
      family = "inet";
      content = ''
        chain prerouting {
          type nat hook prerouting priority dstnat; policy accept;
          # The router forwards 80 and 443 to node-1; hand them to the Gateway.
          # No SNAT, so the Gateway and CrowdSec see the real client IP.
          iifname "wlan0" tcp dport { 80, 443 } dnat ip to 10.30.0.200
        }

        chain forward {
          type filter hook forward priority filter; policy accept;
          # From the home LAN, only replies and the forwarded 80 and 443 reach the lab.
          iifname "wlan0" oifname "labbr0" ct state established,related accept
          iifname "wlan0" oifname "labbr0" ct status dnat accept
          iifname "wlan0" oifname "labbr0" drop
          # The lab may reach the internet, but not start connections to the home LAN.
          iifname "labbr0" ip daddr 192.168.111.0/24 ct state new drop
        }
      '';
    };

    # Route the lab network into the tailnet. The tailnet policy's autoApprovers
    # approve 10.30.0.0/24 for tag:node, so no click in the admin console.
    services.tailscale = {
      # Turns on IP forwarding and loose reverse-path filtering for the subnet router.
      useRoutingFeatures = "server";
      # Applied with `tailscale set` on every switch, unlike extraUpFlags (first login only).
      extraSetFlags = [ "--advertise-routes=10.30.0.0/24" ];
    };
  };
}

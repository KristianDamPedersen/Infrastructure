{ self, ... }: {
  flake.nixosModules.node1Configuration = {
    imports = [
      self.nixosModules.common
      self.nixosModules.zfs
      self.nixosModules.sops
      self.nixosModules.wifi
      self.nixosModules.comin
      self.nixosModules.tailscale
      self.nixosModules.incus
      self.nixosModules.alerts
      self.nixosModules.wifi-watchdog
    ];

    sops.defaultSopsFile = ../../secrets/node-1.sops.yaml;

    networking.hostName = "node-1";
    networking.hostId = "9eb71d93"; # ZFS requires it

    boot.loader.systemd-boot.enable = true;
    boot.loader.efi.canTouchEfiVariables = true;

    time.timeZone = "Europe/Copenhagen";

    system.stateVersion = "26.11"; # Set once at install, never change it afterwards!
  };
}

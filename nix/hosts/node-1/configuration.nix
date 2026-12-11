{ self, ... }: {
  flake.nixosModules.node1Configuration = {
    imports = [
      self.nixosModules.common
      self.nixosModules.zfs
    ];

    networking.hostName = "node-1";
    networking.hostId = "9eb71d93"; # ZFS requires it

    boot.loader.systemd-boot.enable = true;
    boot.loader.efi.canTouchEfiVariables = true;

    time.timeZone = "Europe/Copenhagen";

    system.stateVersion = "26.11"; # Set once at install, never change it afterwards!
  };
}

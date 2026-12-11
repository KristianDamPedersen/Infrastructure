{ ... }: {
  flake.nixosModules.node1Configuration = {
    # Replaces hardware-configuration.nix
    hardware.facter.reportPath = ./facter.json;
  };
}

{ ... }: {
  flake.nixosModules.zfs = {
    boot.supportedFilesystems = [ "zfs" ];
    boot.kernelParams = [ "zfs.zfs_arc_max=536870912" ]; # 512 MiB, see section 3
    services.zfs.autoScrub.enable = true;
  };
}

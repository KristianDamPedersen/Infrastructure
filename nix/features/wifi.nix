{ ... }: {
  flake.nixosModules.wifi = { config, ... }: {
    hardware.enableRedistributableFirmware = true;
    hardware.wirelessRegulatoryDatabase = true;
    boot.extraModprobeConfig = ''
      options cfg80211 ieee80211_regdom=DK
      options rtw88_pci disable_aspm=y
      options rtw88_core disable_lps_deep=y
    '';

    # iwd joins the Wi-Fi, systemd-networkd gets the address over DHCP
    networking.useNetworkd = true;
    networking.wireless.iwd = {
      enable = true;
      settings.DriverQuirks = {
        PowerSaveDisable = "*"; # No Wi-Fi power save
        DefaultInterface = "*"; # Keep the kernels wlp4s0 instead of iwd creating wlan0
      };
    };

    # iwd reads saved networks from /var/lib/iwd/<SSID>.psk; sops-nix fills in the passphrase
    sops.secrets.wifi-passphrase = { };
    sops.templates."khazad-dum.psk" = {
      path = "/var/lib/iwd/khazad-dum.psk";
      content = ''
        [Security]
        Passphrase=${config.sops.placeholder.wifi-passphrase}
      '';
    };
  };
}

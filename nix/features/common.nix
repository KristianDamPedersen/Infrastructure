{ ... }: {
  flake.nixosModules.common = {
    services.openssh = {
      enable = true;
      settings.PasswordAuthentication = false;
    };

    services.logind.settings.Login = {
      HandleLidSwitch = "ignore";
      HandleLidSwitchExternalPower = "ignore";
      HandleLidSwitchDocked = "ignore";
    };

    # Never sleep, whatever happens
    systemd.sleep.settings.Sleep = {
      AllowSuspend = "no";
      AllowHibernation = "no";
      AllowHybridSleep = "no";
      AllowSuspendThenHibernate = "no";
    };

    zramSwap.enable = true; # Compressed swap in memory, which absorbs memory spikes.

    users.users.root.openssh.authorizedKeys.keys = [
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAINb9tvj2b20Ck/sFVaF0v3yz9dFkMoe8d/lJe7qdUzec"
    ];

    nix.settings.experimental-features = [
      "nix-command"
      "flakes"
    ];

    users.motd = "node-1, deployed by comin";

    # Incus requires nftables, also where our lab rules will go.
    networking.nftables.enable = true;
  };
}

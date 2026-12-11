{ ... }: {
  flake.nixosModules.common = {
    services.openssh = {
      enable = true;
      settings.PasswordAuthentication = false;
    };

    users.users.root.openssh.authorizedKeys.keys = [
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAINb9tvj2b20Ck/sFVaF0v3yz9dFkMoe8d/lJe7qdUzec"
    ];

    nix.settings.experimental-features = [
      "nix-command"
      "flakes"
    ];
  };
}

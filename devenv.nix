{ pkgs, ... }: {
    packages = [ pkgs.sops pkgs.age pkgs.secretspec pkgs.ssh-to-age pkgs.opentofu ];

    # sops fetches the private key from 1password when it needs it.
    env.SOPS_AGE_KEY_CMD = ''op read "op://Private/infrastructure-admin-key/credential"'';
  }

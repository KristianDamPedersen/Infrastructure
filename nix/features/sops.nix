{ inputs, ... }: {
  flake.nixosModules.sops = {
    imports = [ inputs.sops-nix.nixosModules.sops ];

    # Decrypt with the host's SSH key, converted to age.
    sops.age.sshKeyPaths = [ "/etc/ssh/ssh_host_ed25519_key" ];
  };
}

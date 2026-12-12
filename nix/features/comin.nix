{ inputs, ... }: {
  flake.nixosModules.comin = {
    imports = [ inputs.comin.nixosModules.comin ];

    services.comin = {
      enable = true;
      remotes = [
        {
          name = "origin";
          url = "https://github.com/KristianDamPedersen/Infrastructure.git";
          branches.main.name = "main";
        }
      ];
    };
  };
}

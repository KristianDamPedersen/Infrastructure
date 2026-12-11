{ self, inputs, ... }: {
  flake.nixosConfigurations.node-1 = inputs.nixpkgs.lib.nixosSystem {
    modules = [ self.nixosModules.node1Configuration ];
  };
}

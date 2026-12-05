{
  description = "TODO";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.05";
  inputs.flake-utils.url = "github:numtide/flake-utils";
  inputs.cargonix.url = "path:/home/user/dev/github.com/frederic-arr/cargonix";

  outputs =
    {
      self,
      nixpkgs,
      flake-utils,
      cargonix
    }:
    flake-utils.lib.eachDefaultSystem (
      system:
      let
        cargo = cargonix.cargo {
          inherit system;
        };
      in {
        apps.generate = cargo.generate;
      }
    );
}
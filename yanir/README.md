## Usage

```nix
{
  description = "Description for the project";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.05";
  inputs.flake-utils.url = "github:numtide/flake-utils";
  inputs.nixrs.url = "github:frederic-arr/nixrs";

  outputs = {
    self,
    nixpkgs,
    flake-utils,
    nixrs
  }:
  flake-utils.lib.eachDefaultSystem (
    system:
    let
      pkgs = import nixpkgs {
        inherit system;
      };
      lib = pkgs.lib;

      cargo = nixrs.mkCargp ./.;
    in
    {
        
        checks = cargo.checks;
    }
  );
}
```
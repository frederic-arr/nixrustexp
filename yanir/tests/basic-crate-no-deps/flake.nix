{
  description = "Description for the project";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/93a9ed0";
  inputs.flake-utils.url = "github:numtide/flake-utils/cd48955";

  outputs =
  {
    self,
    nixpkgs,
    flake-utils,
  }:
  flake-utils.lib.eachDefaultSystem (
    system:
    let
      pkgs = import nixpkgs {
        inherit system;
      };
      lib = pkgs.lib;

      /*
        profile.${name}.features = list;
        profile.${name}.nativeBuildInputs = list;
        profile.${name}.buildInputs = list;

        profile.${name}.targets.${target}.features = list;
        profile.${name}.targets.${target}.nativeBuildInputs = list;
        profile.${name}.targets.${target}.buildInputs = list;
      */
      generator = {
        profiles = {
          release = { };
          debug = { };
        };

        # all = { features = [ ]; nativeBuildInputs = [ ]; buildInputs = [ ]; };
        # default = { features = [ ]; nativeBuildInputs = [ ]; buildInputs = [ ]; };
      };

      cargo = pkgs.callPackage ./Cargo.nix { };
    in
    cargo.flake // {
      formatter = pkgs.nixfmt;
    }
  );
}
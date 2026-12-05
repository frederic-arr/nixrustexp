{
  description = "TODO";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.05";
  inputs.flake-utils.url = "github:numtide/flake-utils";
  inputs.rust-overlay.url = "github:oxalica/rust-overlay";

  outputs =
    {
      self,
      nixpkgs,
      flake-utils,
      rust-overlay,
    }:
    flake-utils.lib.eachDefaultSystem (
      system:
      let
        pkgs = import nixpkgs {
          inherit system;
        };
      in
      {
        formatter = pkgs.nixfmt;
      }
    )
    // {
      cargo =
        {
          system,
        }:
        let
          overlays = [rust-overlay.overlays.default];
          pkgs = import nixpkgs {
            inherit system overlays;
          };
          lib = pkgs.lib;
          rustToolchain = (pkgs.rust-bin.fromRustupToolchainFile ./rust-toolchain.toml);
        in
        {
          generate = {
            type = "app";
            program = lib.getExe (
              pkgs.writeShellApplication {
                name = "cargonix-generate";
                runtimeInputs = [ rustToolchain ];
                text = ''
                  cargo build -Z unstable-options --unit-graph --locked
                '';
              }
            );
          };
        };
    };
}

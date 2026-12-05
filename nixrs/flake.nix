{
  description = "TODO";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.05";
  inputs.flake-utils.url = "github:numtide/flake-utils";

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

        nixrs = import ./lib {
          inherit lib pkgs;
        };

        mkTest = p: nixrs.cargo {
          graph = builtins.fromJSON (builtins.readFile (./tests + "/${p}/unit-graph.json"));
          lock = builtins.fromTOML (builtins.readFile (./tests + "/${p}/Cargo.lock"));
        };

        # single-crate = (mkTest "single-crate").workspace.single-crate;
        single-crate = (import ./tests/single-crate/target.nix { inherit pkgs; }).workspace.single-crate.bin;
        single-crate-chk = (import ./tests/single-crate/target.nix { inherit pkgs; }).workspace.single-crate.clippy;
        single-crate-with-deps = (import ./tests/single-crate-with-deps/target.nix { inherit pkgs; }).workspace.single-crate-with-deps;
      in
      {
        inherit single-crate-chk;
        formatter = pkgs.nixfmt;
        # inherit graph;
        # # crate = graph."registry+https://github.com/rust-lang/crates.io-index@itoa@1.0.18".build.lib;
        # no-dependencies = no-dependencies."path+file:///home/user/dev/github.com/frederic-arr/nixrs/examples/no-dependencies@0.1.0".build;
      }
    );
}

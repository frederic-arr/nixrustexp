# rustnix: pure-Nix flake library building cargo workspaces with per-crate
# derivations. No IFD, no eval-time network.
{
  description = "rustnix — build cargo workspaces with per-crate Nix derivations";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-25.05";
    rust-overlay = {
      url = "github:oxalica/rust-overlay";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    systems.url = "github:nix-systems/default";
  };

  outputs =
    {
      self,
      nixpkgs,
      rust-overlay,
      systems,
    }:
    let
      lib = nixpkgs.lib;

      # nix-systems/default (pinned) does not include x86_64-darwin; union
      # with the four common systems so every consumer platform gets a lib.
      supportedSystems = lib.unique (
        (import systems)
        ++ [
          "x86_64-linux"
          "aarch64-linux"
          "x86_64-darwin"
          "aarch64-darwin"
        ]
      );

      forAllSystems = lib.genAttrs supportedSystems;

      pkgsOf = system: import nixpkgs { inherit system; };
    in
    {
      lib = forAllSystems (
        system:
        let
          pkgs = pkgsOf system;
        in
        import ./lib {
          inherit pkgs self;
          rustOverlay = rust-overlay.overlays.default;
        }
      );

      packages = forAllSystems (
        system:
        let
          pkgs = pkgsOf system;
          rustnix = self.lib.${system};
          cargo = rustnix.mkWorkspace {
            inherit pkgs;
            root = ./example;
          };
          # phase 8 demo: features + env overrides (req 7 / req 13)
          cargoOvr = rustnix.mkWorkspace {
            inherit pkgs;
            root = ./example;
            features.example-crate = [ "extra" ];
            overrides.example-crate.env.RN_OVERRIDES_APPLIED = "1";
          };
        in
        {
          rustnix-scan = (pkgsOf system).callPackage ./tools/scan { };
          example-crate = cargo.crates.example-crate.out;
          example-crate-check = cargo.crates.example-crate.check;
          example-crate-test = cargo.crates.example-crate.test;
          example-variant = cargoOvr.crates.example-crate.out;
          # phase 9 gate: cross-compile for aarch64-unknown-linux-gnu
          example-crate-cross =
            (rustnix.mkWorkspace {
              pkgs = pkgs.pkgsCross.aarch64-multiplatform;
              root = ./example;
            }).crates.example-crate.out;
          workspace-test = cargo.workspace.test;
          workspace-clippy = cargo.workspace.clippy;
          workspace-nextest = cargo.workspace.nextest;
          default = self.packages.${system}.example-crate;
        }
      );

      apps = forAllSystems (system: {
        rustnix-scan = {
          type = "app";
          program = "${self.packages.${system}.rustnix-scan}/bin/rustnix-scan";
        };
        default = self.apps.${system}.rustnix-scan;
      });

      devShells = forAllSystems (
        system:
        let
          pkgs = pkgsOf system;
        in
        {
          default = pkgs.mkShell {
            packages = with pkgs; [
              rustc
              cargo
              clippy
              rustfmt
              cargo-nextest
              nixfmt-rfc-style
            ];
          };
        }
      );

      checks = forAllSystems (
        system:
        let
          pkgs = pkgsOf system;
          # Pure-Nix unit tests: the check derivation fails when any test
          # reports ok == false.
          unit = import ./tests { lib = pkgs.lib; };
        in
        {
          unit-tests =
            pkgs.runCommand "rustnix-unit-tests"
              {
                result = if unit.pass then "ok" else "fail";
                failures = if unit.pass then "" else builtins.concatStringsSep "," unit.failures;
              }
              ''
                if [ "$result" != "ok" ]; then
                  echo "failing tests: $failures" >&2
                  exit 1
                fi
                echo "rustnix: ${toString unit.count} unit tests passed" > $out
              '';
          formatting =
            pkgs.runCommand "nixfmt-check"
              {
                nativeBuildInputs = [ pkgs.nixfmt-rfc-style ];
                src = self;
              }
              ''
                # Fail on any file that would be reformatted.
                find $src -name '*.nix' -print0 \
                  | xargs -0 -I{} sh -c 'nixfmt --check {} || exit 255'
                touch $out
              '';
        }
      );

      formatter = forAllSystems (system: (pkgsOf system).nixfmt-rfc-style);
    };
}

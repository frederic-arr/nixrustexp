# Example consumer flake for the rustnix demo workspace.
#
# This is what a downstream workspace's flake.nix looks like. The inputs use
# a local `path` so the example works before rustnix is pushed anywhere;
# replace `rustnix.url` with e.g. "github:frederic-arr/rustnix" when it is.
#
# Note: the workspace record is named `ws` — naming it `cargo` would shadow
# the cargo package inside `with`-scoped package lists (`with` has lower
# precedence than `let`).
{
  description = "rustnix example workspace consumer";

  inputs = {
    rustnix.url = "path:../";
    nixpkgs.follows = "rustnix/nixpkgs";
  };

  outputs =
    {
      self,
      rustnix,
      nixpkgs,
    }:
    let
      inherit (nixpkgs) lib;

      systems = [
        "x86_64-linux"
        "aarch64-linux"
        "x86_64-darwin"
        "aarch64-darwin"
      ];
      forAllSystems = f: lib.genAttrs systems f;

      # One workspace record per system; `root = self` treats this flake's
      # source tree as the workspace root. rustnix reads the committed
      # rustnix.json from it and gates its freshness at eval time.
      ws = forAllSystems (
        system:
        rustnix.lib.${system}.mkWorkspace {
          pkgs = nixpkgs.legacyPackages.${system};
          root = self;
          profile = "release";
          # clippy-only flags (never applied to out/test builds) — the
          # analogue of `cargo clippy -- -D warnings`
          clippyArgs = [
            "-D" "warnings"
          ];
        }
      );
    in
    {
      # Per-crate build outputs.
      packages = forAllSystems (system: {
        example-crate = ws.${system}.crates.example-crate.out;
        default = ws.${system}.crates.example-crate.out;
      });

      # Checks reuse the same dep rlibs as the packages: per-crate variants
      # plus thin workspace aggregates.
      checks = forAllSystems (system: {
        example-crate-check = ws.${system}.crates.example-crate.check;
        example-crate-test = ws.${system}.crates.example-crate.test;
        workspace-test = ws.${system}.workspace.test;
        workspace-clippy = ws.${system}.workspace.clippy;
        workspace-nextest = ws.${system}.workspace.nextest;
      });

      apps =
        let
          mkApp =
            system:
            let
              crateOut = ws.${system}.crates.example-crate.out;
            in
            {
              example-crate = {
                type = "app";
                program = "${crateOut}/bin/example-crate";
              };
              default = {
                type = "app";
                program = "${crateOut}/bin/example-crate";
              };
              # The scan workflow: run from the workspace root (this
              # directory) after every change to Cargo.toml / Cargo.lock /
              # rust-toolchain* / .cargo/config*. It writes the committed
              # rustnix.json that the library reads; eval fails until the
              # updated artifact is committed. Freshness is additionally
              # gated on every eval (see rustnix.checkScanFreshFor for
              # explicit CI usage).
              rustnix-scan = rustnix.apps.${system}.rustnix-scan;
            };
        in
        forAllSystems mkApp;

      devShells = forAllSystems (system: {
        default = nixpkgs.legacyPackages.${system}.mkShell {
          name = "example-devshell";
          packages = with nixpkgs.legacyPackages.${system}; [
            rustc
            cargo
            clippy
            rustfmt
            cargo-nextest
            jq
          ];
        };
      });

      formatter = forAllSystems (system: nixpkgs.legacyPackages.${system}.nixfmt-rfc-style);
    };
}

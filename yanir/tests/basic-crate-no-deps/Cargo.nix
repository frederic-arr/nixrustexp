{ pkgs, ... }:
let
  commonArgs = {
    crateName = "basic-crate-no-deps";
    version = "0.1.0";
    src = ./.;
    edition = "2024";
    crateType = [ "bin" ];
  };

  packages = {
    basic-crate-no-deps = rec {
      build = pkgs.buildRustCrate commonArgs;
      clippy = build.override {
        useClippy = true;
        capLints = "forbid";
        extraRustcOpts = [
          "-Dwarnings"
          "-Wclippy::all"
        ];
      };

      test = build.override {
        # buildTests = true;
        crateType = [ "bin" ];
      };
    };
  };

  workspace = {
    clippy = [ packages.basic-crate-no-deps.clippy ];
    test = [ packages.basic-crate-no-deps.test ];
  };
in
rec {
  inherit workspace packages;
  flake = {
    packages = {
      basic-crate-no-deps = packages.basic-crate-no-deps.build;
    };
    checks = {
      clippy = pkgs.symlinkJoin {
        name = "clippy-checks";
        paths = workspace.clippy;
      };

      test = pkgs.symlinkJoin {
        name = "test-checks";
        paths = workspace.test;
      };
    };
  };
}

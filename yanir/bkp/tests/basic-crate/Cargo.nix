{ pkgs, lib, ... }:
let
  profiles = rec {
    dev = {
      codegen = {
        opt-level = 0;
        debuginfo = 2;
        # split-debuginfo = '...';
        strip = "none";
        debug-assertions = true;
        overflow-checks = true;
        lto = false;
        panic = "unwind";
        incremental = true;
        codegen-units = 256;
        rpath = false;
      };
    };
    debug = dev // {};
    release = {
      codegen = {
        opt-level = 3;
        debuginfo = 0;
        # split-debuginfo = '...';
        strip = "none";
        debug-assertions = false;
        overflow-checks = false;
        lto = false;
        panic = "unwind";
        incremental = false;
        codegen-units = 16;
        rpath = false;
      };
    };
    test = dev // {};
    bench = release // {};
  };

  mkRustcArgs = {
    profile ? profiles.release,
    codegen ? {},
  }: let
    codegen' = profile.codegen // codegen;
    codegen'' = builtins.map (it: "-C");
  in [

  ];
in
{
  workspace.crates."basic-crate".bins."basic-crate" = pkgs.buildRustCrate {
    crateName = "basic-crate";
    version = "0.1.0";
    src = ./.;
    edition = "2024";

    crateType = [ "bin" ];
    crateBin = "basic-crate";
    features = [ "default" ];

    codegen = {
      opt-level = "3";
      lto = "";
      # codegen_backend = "";
      # codegen_units = "";
      debuginfo = "0";
      # split_debuginfo = "";
      debug-assertions = "false";
      overflow-checks = "false";
      rpath = "false";
      incremental = "false";
      panic = "unwind";
      strip = "debuginfo";
    };
  };
}

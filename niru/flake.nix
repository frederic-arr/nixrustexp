{
  description = "TODO";

  inputs.flake-parts.url = "github:hercules-ci/flake-parts";
  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";

  outputs = inputs@{ flake-parts, ... }:
    flake-parts.lib.mkFlake { inherit inputs; } {
      debug = true;
      systems = [ "x86_64-linux" "aarch64-linux" ];
      perSystem = { config, self', inputs', pkgs, system, ... }:
      let
        src = pkgs.writeTextFile {
          name = "src";
          destination = "/src/main.rs";
          text = ''
            fn main() {
              println!("Hello, world!");
            }
          '';
        };

        mkRustUnit = {
          src,
          entrypoint,
          crate_types
        }:
        let
          drv = pkgs.stdenv.mkDerivation {
            inherit src;
            name = "basic";
            nativeBuildInputs = [
              pkgs.rustc
              pkgs.clippy
            ];
            buildPhase = ''
              runHook preBuild
              clippy-driver $src/src/main.rs
              runHook postBuild
            '';
            checkPhase = ''
              runHook preCheck
              clippy-driver $src/src/main.rs
              runHook postCheck
            '';
            installPhase = ''
              runHook preInstall
              mkdir -p $out/bin/
              cp main $out/bin/
              ls -lah
              echo $build
              exit 1
              runHook postInstall
            '';
          };
        in drv;

        crate = pkgs.stdenv.mkDerivation {
          inherit src;
          name = "basic";
          nativeBuildInputs = [
            pkgs.rustc
            pkgs.clippy
          ];
          buildPhase = ''
            runHook preBuild
            rustc $src/src/main.rs
            runHook postBuild
          '';
          checkPhase = ''
            runHook preCheck
            clippy-driver $src/src/main.rs
            runHook postCheck
          '';
          installPhase = ''
            runHook preInstall
            mkdir -p $out/bin/
            cp main $out/bin/
            runHook postInstall
          '';
        };
      in
      {
        packages.basic = crate.overrideAttrs (_: {
          doCheck = false;
        });
        checks.basic = crate.overrideAttrs (_: {
          dontBuild = true;
          doCheck = true;
        });
      };
    };
}

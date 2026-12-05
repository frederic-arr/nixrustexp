{
  description = "Description for the project";

  inputs.flake-parts.url = "github:hercules-ci/flake-parts";
  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";

  outputs = inputs@{ nixpkgs, flake-parts, ... }:
    flake-parts.lib.mkFlake { inherit inputs; } {
      imports = [
        # To import an internal flake module: ./other.nix
        # To import an external flake module:
        #   1. Add foo to inputs
        #   2. Add foo as a parameter to the outputs function
        #   3. Add here: foo.flakeModule

      ];
      systems = [ "x86_64-linux" "aarch64-linux" "aarch64-darwin" "x86_64-darwin" ];
      perSystem = { config, self', inputs', pkgs, system, ... }: {
        # Per-system attributes can be defined here. The self' and inputs'
        # module parameters provide easy access to attributes of the same
        # system.

        # Equivalent to  inputs'.nixpkgs.legacyPackages.hello;
        packages.default = pkgs.hello;
        packages.bob = pkgs.buildRustCrate {
            crateName = "clippy-deny-fail";
            version = "0.1.0";
            useClippy = true;
            capLints = "forbid";
            # extraRustcOpts = [
            #   "-Dwarnings"
            #   "-Wclippy::all"
            # ];
            lints.clippy.eq_op = "deny";
            src = pkgs.writeTextFile {
              name = "src";
              destination = "/src/lib.rs";
              text = ''
                pub fn check() -> bool {
                  1 == 1
                }
              '';
            };
        };
      };
      flake = {
        # The usual flake attributes can be defined here, including system-
        # agnostic ones like nixosModule and system-enumerating ones, although
        # those are more easily expressed in perSystem.

      };
    };
}

{ pkgs }:
let
  fetchCrateRegistry = { crate, version, sha256sum }:
  let
    url = "https://static.crates.io/crates/${crate}/${version}/download";
    archive = pkgs.fetchurl {
      inherit url;
      name = "src-${crate}-${version}.tar.gz";
      hash = builtins.convertHash {
        hashAlgo = "sha256";
        hash = sha256sum;
        toHashFormat = "sri";
      };
    };
    unpacked = pkgs.runCommand "crate-src-${crate}-${version}" {} ''
      mkdir $out
      tar -xvf "${archive}" -C $out --strip-components=1
    '';
  in unpacked;




  sources = {
    "single-crate@0.1.0" = ./.;
  };

  crates = {
    "single-crate@0.1.0" = let
      commonArgs = {
        crateName = "single-crate";
        version = "0.1.0";
        src = sources."single-crate@0.1.0";
        edition = "2024";
        crateType = [ "bin" ];
      };
    in {
      # bin = pkgs.buildRustCrate commonArgs // {
      # };
      clippy = pkgs.buildRustCrate (commonArgs // {
        useClippy = true;
        capLints = "forbid";
        extraRustcOpts = [
          "-Dwarnings"
          "-Wclippy::all"
        ];
        lints.clippy.eq_op = "deny";
      });
    };
  };

  workspace = {
    single-crate = crates."single-crate@0.1.0";
  };
in
{
  inherit workspace;
}

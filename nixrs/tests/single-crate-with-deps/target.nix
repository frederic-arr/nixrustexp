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
    "single-crate-with-deps@0.1.0" = ./.;
    "zmiji@1.0.23" = fetchCrateRegistry {
      crate = "zmij";
      version = "1.0.23";
      sha256sum = "29666d0abbfad1e3dc4dcf6144730dd3a3ab225bbbdac83319345b1b44ccfc1b";
    };
  };

  crates = {
    "single-crate-with-deps@0.1.0" = pkgs.buildRustCrate {
      crateName = "single-crate-with-deps";
      version = "0.1.0";
      src = sources."single-crate-with-deps@0.1.0";
      edition = "2024";
      crateType = [ "bin" ];
      dependencies = [ crates."zmiji@1.0.23" ];
    };

    "zmiji@1.0.23" = pkgs.buildRustCrate {
      crateName = "zmij";
      version = "1.0.23";
      edition = "2021";
      crateType = [ "lib" ];
      src = sources."zmiji@1.0.23";
    };
  };

  workspace = {
    single-crate-with-deps = crates."single-crate-with-deps@0.1.0";
  };
in
{
  inherit workspace;
}

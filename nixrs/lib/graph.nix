{ lib, pkgs ? import <nixpkgs> }:
{ data, lock }:
let
  units = data.units;
  resolvedLock = builtins.listToAttrs (map (dep: {
      name = if dep ? source then
          if lib.hasPrefix "registry+" dep.source then
            lib.strings.concatStringsSep "#" [(dep.source or "") (lib.strings.concatStringsSep  "@" [dep.name dep.version])]
          else
            lib.strings.concatStringsSep "#" [dep.source dep.version]
        else
          lib.strings.concatStringsSep  "@" [dep.name dep.version];
      value = dep;
    })
    lock.package
  );

  resolvedData = builtins.genList (i:
    let
      edition = unit.target.edition;
      crateType = unit.target.crate_types;

      unit = builtins.elemAt units i;
      parts = lib.splitString "#" unit.pkg_id;
      pkg-parts = lib.splitString "@" (builtins.elemAt parts 1);
      name = builtins.elemAt pkg-parts 0;
      version = builtins.elemAt pkg-parts 1;
      lock-data = resolvedLock.${unit.pkg_id};
      source-parts = builtins.split "\\+" lock-data.source;
      source-type = builtins.elemAt source-parts 0;
      source-uri = builtins.elemAt source-parts 1;
      sha256sum = lock-data.checksum or null;
      srcTarball = pkgs.fetchurl {
        name = "${name}-${version}.tar.gz";
        url = "https://static.crates.io/crates/${name}/${version}/download";
        hash = builtins.convertHash {
          hashAlgo = "sha256";
          hash = sha256sum;
          toHashFormat = "sri";
        };
      };
      src = pkgs.runCommand "crate-${name}-${version}" {
      } ''
        mkdir $out
        tar -xvf "${srcTarball}" -C $out --strip-components=1
      '';
      build = pkgs.buildRustCrate {
        inherit version src edition crateType;
        crateName = name;
      };
      dependencies = map
        (dep: (builtins.elemAt resolvedData dep.index).build)
        unit.dependencies;
    in
    {
      inherit name version sha256sum unit source-type source-uri src  edition build dependencies;
      id = builtins.replaceStrings ["#"] ["@"] unit.pkg_id;
      lock = lock-data;
    }
  ) (builtins.length units);

  byId = builtins.listToAttrs (map
    (unit: {
      name = unit.id;
      value = unit;
    })
    resolvedData
  );
in byId

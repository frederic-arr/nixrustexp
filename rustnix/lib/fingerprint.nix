# Fingerprint freshness for rustnix.json, recomputed in pure Nix.
#
# This must agree exactly with the shell side (tools/scan/default.nix):
#   - hashed file set: every Cargo.toml, Cargo.lock, rust-toolchain,
#     rust-toolchain.toml anywhere under the root, plus .cargo/config.toml
#     and .cargo/config at the root;
#   - traversal skips directories named .git, target, node_modules;
#   - file list sorted byte-lexicographically (Nix string ordering);
#   - canonical text:
#       rustnix-fingerprint-v1\n
#       schema\t1\n
#       profile\t<profile>\n
#       file\t<relpath>\n
#       hash\t<sha256-hex>\n
#       ...
#   - fingerprint = sha256 of that text.

{ lib }:

let
  skipDirs = [
    ".git"
    "target"
    "node_modules"
  ];
  hashedNames = [
    "Cargo.toml"
    "Cargo.lock"
    "rust-toolchain"
    "rust-toolchain.toml"
  ];
  configNames = [
    "config.toml"
    "config"
  ];

  fileHash = tree: f: builtins.hashString "sha256" (builtins.readFile (tree + "/${f}"));

  filesOfUnsorted =
    tree:
    let
      go =
        prefix: dir:
        lib.concatLists (
          lib.mapAttrsToList (
            name: type:
            if type == "directory" then
              if lib.elem name skipDirs then [ ] else go (prefix ++ [ name ]) (dir + "/${name}")
            else if
              lib.elem name hashedNames
              || (lib.elem name configNames && lib.elemAt prefix (lib.length prefix - 1) == ".cargo")
            then
              [ (lib.concatStringsSep "/" (prefix ++ [ name ])) ]
            else
              [ ]
          ) (builtins.readDir dir)
        );
    in
    go [ ] tree;

  compute =
    tree: profile:
    let
      files = lib.sort (a: b: a < b) (filesOfUnsorted tree);
      body = lib.concatStrings [
        "rustnix-fingerprint-v1\n"
        "schema\t1\n"
        "profile\t${profile}\n"
        (lib.concatStrings (
          lib.concatMap (f: [
            "file\t${f}\n"
            "hash\t${fileHash tree f}\n"
          ]) files
        ))
      ];
    in
    {
      inherit files;
      fingerprint = builtins.hashString "sha256" body;
    };
in
{
  inherit filesOfUnsorted compute fileHash;

  # Verify the artifact at `tree + "/rustnix.json"` is fresh for `tree`.
  # Returns the artifact document; throws an actionable error naming the
  # first detected discrepancy: new file, removed file, or stale hash.
  checkFresh =
    tree:
    let
      doc = builtins.fromJSON (builtins.readFile (tree + "/rustnix.json"));
      storedProfile = doc.profile or "";
      storedFiles = doc.fingerprint_files or null;
      storedFingerprint = doc.fingerprint or null;
      recomputed = compute tree storedProfile;
      newFiles = lib.filter (f: !lib.elem f storedFiles) recomputed.files;
      removedFiles = lib.filter (f: !lib.elem f recomputed.files) storedFiles;
    in
    if !builtins.isList storedFiles then
      builtins.throw "rustnix.json is missing fingerprint_files; create the artifact with: nix run .#rustnix-scan"
    else if storedFingerprint == null then
      builtins.throw "rustnix.json is missing fingerprint; create the artifact with: nix run .#rustnix-scan"
    else if newFiles != [ ] then
      builtins.throw "rustnix.json is stale: '${lib.head newFiles}' appeared after the last scan; run: nix run .#rustnix-scan"
    else if removedFiles != [ ] then
      builtins.throw "rustnix.json is stale: scanned file '${lib.head removedFiles}' no longer exists; run: nix run .#rustnix-scan"
    else if recomputed.fingerprint != storedFingerprint then
      builtins.throw "rustnix.json is stale: a scanned file changed (Cargo.toml / Cargo.lock / rust-toolchain / .cargo config); run: nix run .#rustnix-scan"
    else
      doc;
}

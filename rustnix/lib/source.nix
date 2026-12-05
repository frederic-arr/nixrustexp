# Source filtering (req 15): per-crate and workspace source filtering.
#
# Nix filter hooks receive absolute store paths; paths are normalized to be
# relative to the filter root and decided per component:
#   - hard-excluded names prune their subtree
#   - components inside an allowed dir (workspace mode) or matching the
#     keep rules survive
#   - directories in keepDirs keep their entire subtree
#   - files in keepFiles survive at any depth
#   - anything else falls through to the user filter (null = drop)

{ lib }:

let
  keepDirs = [
    "src"
    "tests"
    "benches"
    "examples"
    "testdata"
    "assets"
  ];

  keepFiles = [
    "Cargo.toml"
    "Cargo.lock"
    "build.rs"
  ];

  hardExcluded = [
    "target"
    ".git"
    "node_modules"
    ".direnv"
  ];

  # comps vs an allowed dir (component list):
  # true when comps is inside allowed's subtree or is an ancestor of one
  # (container dirs must stay for their descendants to be reachable).
  inAllowed =
    comps: allowed:
    lib.any (
      pref:
      let
        lc = lib.length comps;
        lp = lib.length pref;
        take = n: l: lib.lists.sublist 0 n l;
      in
      if lc >= lp then take lp comps == pref else take lc pref == comps
    ) allowed;

  makeFilter =
    root:
    {
      userFilter ? null,
      allowedDirs ? [ ],
    }:
    let
      base = toString root;
      rel =
        p:
        let
          s = toString p;
        in
        if s == base then [ ] else lib.splitString "/" (lib.removePrefix "${base}/" s);
    in
    path: type:
    let
      comps = rel path;
      h = lib.head comps;
    in
    if comps == [ ] then
      true # the root itself
    # workspace mode: decisions are exclusive to allowed member trees
    # plus top-level manifests
    else if allowedDirs != [ ] then
      inAllowed comps allowedDirs || (builtins.length comps == 1 && lib.elem h keepFiles)
    else if lib.elem h hardExcluded then
      false
    else if type == "directory" then
      if lib.elem h keepDirs then true else userFilter != null && userFilter path type
    else if type == "unknown" then
      false
    else if lib.any (c: lib.elem c keepDirs) comps then
      true
    else if lib.elem h keepFiles then
      true
    else
      userFilter != null && userFilter path type;
in
{
  inherit makeFilter keepDirs keepFiles;

  # filtered source for one crate directory (a workspace member)
  memberSrc =
    {
      root,
      subDir ? ".",
      userFilter ? null,
    }:
    let
      path = if subDir == "." || subDir == "" || subDir == "" then root else root + "/${subDir}";
    in
    lib.cleanSourceWith {
      src = path;
      filter = makeFilter path { inherit userFilter; };
    };

  # filtered workspace root: keeps manifests at any depth plus every member
  # directory passed via `memberDirs` (component lists relative to root).
  workspaceSrc =
    {
      root,
      memberDirs ? [ ],
      userFilter ? null,
    }:
    lib.cleanSourceWith {
      src = root;
      filter = makeFilter root {
        inherit userFilter;
        allowedDirs = memberDirs;
      };
    };
}

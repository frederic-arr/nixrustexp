# rustnix.json -> normalized internal model, with schema validation and
# helpers used to derive build graphs.

{ lib }:

let
  require =
    doc: field: what:
    if doc ? ${field} && doc.${field} != null then
      doc.${field}
    else
      throw "rustnix.json: missing required field '${field}' under ${what} (re-run: nix run .#rustnix-scan)";

  requirePkg =
    p: field:
    if p ? ${field} && p.${field} != null then
      p.${field}
    else
      throw "rustnix.json: package '${p.id or "unknown id"}' is missing field '${field}'";

  # One record per (name, pkg, kind) pair; target_cfg null when ungated.
  normDeps =
    rawDeps:
    let
      flat = lib.concatMap (
        d:
        let
          kinds =
            if d ? dep_kinds && d.dep_kinds != [ ] then
              d.dep_kinds
            else
              [
                {
                  kind = null;
                  target = null;
                }
              ];
        in
        map (dk: {
          name = d.name;
          pkg = d.pkg;
          kind = if dk ? kind && dk.kind != null then dk.kind else "normal";
          target_cfg = dk.target or null;
          rename = d.rename or null;
        }) kinds
      ) rawDeps;
    in
    lib.sort (a: b: (a.name + a.pkg + a.kind) < (b.name + b.pkg + b.kind)) flat;

  pruneTarget = t: {
    name = t.name or "";
    kind = t.kind or [ ];
    crate_types = t.crate_types or [ ];
    edition = t.edition or "2015";
    src_path = t.src_path or "";
  };

  pruneDep = d: {
    name = d.name;
    req = d.req or "";
    optional = d.optional or false;
    features = d.features or [ ];
    default_features = if d ? default_features then d.default_features else true;
  };

  prunePkg =
    p:
    # src_path in cargo metadata is relative to the workspace root for
    # members and absolute into ~/.cargo/registry for registry crates
    # (tarballs unpack as <name>-<version>/...). Builders cd into the
    # crate's own root, so normalize to crate-root-relative.
    let
      mdir = dirOf (p.manifest_path or ".");
      mdirRel = if mdir == "." || mdir == "" then "" else mdir;
      srcRel =
        sp:
        if lib.hasPrefix "/" sp then
          let
            parts = lib.strings.splitString "/${p.name}-${p.version}/" sp;
          in
          if builtins.length parts > 1 then lib.last parts else sp
        else if mdirRel == "" then
          sp
        else if lib.hasPrefix "${mdirRel}/" sp then
          lib.removePrefix "${mdirRel}/" sp
        else
          sp;
    in
    {
      id = p.id;
      name = requirePkg p "name";
      version = p.version or "";
      source = p.source or null;
      checksum = p.checksum or null;
      edition = p.edition or "2015";
      links = p.links or null;
      manifest_path = p.manifest_path or "";
      targets = map (
        t:
        (pruneTarget t)
        // {
          src_path = srcRel (pruneTarget t).src_path;
        }
      ) (p.targets or [ ]);
      dependencies = map pruneDep (p.dependencies or [ ]);
    };

  # Path-dep package ids embed absolute workspace paths (cargo emits
  # `path+file://<abs>#name@ver`). Rewrite every id reference to a
  # manifest-relative canonical id so the committed artifact stays
  # machine-independent. Registry ids (registry+https://...) are already
  # machine-independent and pass through.
  idCanonical = p: if p.source == null then "path:${dirOf p.manifest_path}" else p.id;
in
{
  inherit require;

  # Load the artifact rooted at `tree` (the workspace root inside the flake
  # source) and normalize it. `fresh` is the freshness gate from
  # lib/fingerprint.nix and always runs first.
  load =
    { tree, fresh }:
    let
      doc = fresh tree;
      _schema = require doc "schema" "rustnix.json";
      rawPkgs = map prunePkg (require doc "packages" "rustnix.json");
      idFix = lib.listToAttrs (map (p: lib.nameValuePair p.id (idCanonical p)) rawPkgs);
      fixId = id: idFix.${id} or (throw "rustnix: resolve references unknown package id '${id}'");
      pkgs = map (p: p // { id = fixId p.id; }) rawPkgs;

      # cargo metadata does not carry per-package checksums; take them from
      # the committed Cargo.lock (checksum-pinned fetches, req: no IFD).
      lock = builtins.fromTOML (builtins.readFile (tree + "/Cargo.lock"));
      checksumOf =
        name: version:
        let
          hits = lib.filter (
            lp: (lp.name or "") == name && (lp.version or "") == version && lp ? checksum
          ) lock.package;
        in
        if hits == [ ] then null else (lib.head hits).checksum;
      pkgsWithSums = map (
        p:
        p
        // {
          checksum = if p.source != null then checksumOf p.name p.version else null;
        }
      ) pkgs;
      resolve = require doc "resolve" "rustnix.json";
      nodeFix =
        n:
        n
        // {
          id = fixId n.id;
          deps = map (d: d // { pkg = fixId d.pkg; }) (n.deps or [ ]);
        };
      nodes = map nodeFix (require resolve "nodes" "resolve");
      memberIds = lib.sort (a: b: a < b) (map fixId (require doc "workspace_members" "rustnix.json"));
      defaultIds =
        if doc ? workspace_default_members && doc.workspace_default_members != [ ] then
          lib.sort (a: b: a < b) (map fixId doc.workspace_default_members)
        else
          memberIds;
      pkgsById = lib.listToAttrs (map (p: lib.nameValuePair p.id p) pkgs);
      nodesById = lib.listToAttrs (map (n: lib.nameValuePair n.id n) nodes);
      lookupNode =
        id:
        nodesById.${id}
          or (throw "rustnix: no resolve node for id '${id}' (re-run: nix run .#rustnix-scan)");

      lookupPackage =
        id:
        pkgsById.${id}
          or (throw "rustnix: no package entry for id '${id}' (re-run: nix run .#rustnix-scan)");

      memberPkgs = map lookupPackage defaultIds;
    in
    rec {
      inherit tree;

      scanProfile = doc.profile or "";
      profiles = doc.profiles or { };
      rustflags = doc.rustflags or [ ];

      packages = pkgsWithSums;
      memberIds = defaultIds;
      members = memberPkgs;

      packageById = lookupPackage;
      packageByNameVersion =
        name: version:
        let
          hits = lib.filter (p: p.name == name && p.version == version) pkgs;
        in
        if hits == [ ] then
          throw "rustnix: no package '${name} ${version}' in the dependency graph"
        else
          lib.head hits;

      # Workspace-member lookup by name; members only (req 9).
      packageByName =
        name:
        let
          hits = lib.filter (p: p.name == name) memberPkgs;
        in
        if hits == [ ] then
          throw "rustnix: '${name}' is not a default workspace member; transitive crates are not exposed as targets. Available members: ${
            lib.concatStringsSep ", " (map (p: p.name) memberPkgs)
          }"
        else if lib.length hits > 1 then
          throw "rustnix: multiple workspace members named '${name}'; disambiguate with packageByNameVersion"
        else
          lib.head hits;

      resolveRoot = if resolve.root == null then null else fixId resolve.root;
      nodeById = lookupNode;
      resolvedFeatures = id: require (nodeById id) "features" "resolve node '${id}'";
      depsOf = id: normDeps (nodeById id).deps;

      isProcMacro = p: lib.elem "proc-macro" (lib.concatMap (t: t.kind) p.targets);
      hasBuildScript = p: lib.elem "custom-build" (lib.concatMap (t: t.kind) p.targets);
      buildScriptTargetsOf = p: lib.filter (t: lib.elem "custom-build" t.kind) p.targets;
      libTargetsOf = p: lib.filter (t: lib.elem "lib" t.kind || lib.elem "proc-macro" t.kind) p.targets;
      libTargetOf =
        p:
        if libTargetsOf p == [ ] then
          throw "rustnix: package '${p.name}' has no lib/proc-macro target but is used as a dependency"
        else
          lib.head (libTargetsOf p);
    };
}

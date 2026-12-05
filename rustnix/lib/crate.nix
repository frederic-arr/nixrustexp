# One derivation per crate: direct rustc invocation per target (no cargo
# at build time). The builder script (crate-builder.sh) is static bash and
# reads everything through env/passAsFile — response files carry one
# complete rustc argument per line (rustc's @file format).
{ lib }:

let
  # ["--cfg" "feature=\"x\""] rsp token lines
  featureLines =
    features:
    lib.concatMap (f: [
      "--cfg"
      ''feature="${f}"''
    ]) features;

  debugInfoLines =
    v:
    let
      n =
        if v == null || v == "0" || v == false || v == "none" then
          null
        else if v == "1" || v == "limited" || v == "line-tables-only" then
          "1"
        else if v == true || v == "2" || v == "full" then
          "2"
        else
          toString v;
    in
    if n == null then
      [ ]
    else
      [
        "-C"
        "debuginfo=${n}"
      ];

  boolOf = v: v == true || v == "yes" || v == "on";

  # [profile.<name>] table mapped to rustc -C tokens (with cargo defaults).
  profileTokens =
    profileName: profiles:
    let
      defaults =
        if profileName == "release" then
          {
            opt-level = "3";
            debug = "0";
            debug-assertions = false;
            overflow-checks = false;
          }
        else
          {
            opt-level = "0";
            debug = "2";
            debug-assertions = true;
            overflow-checks = true;
          };
      t = lib.attrByPath [ profileName ] { } profiles;
      v = k: if t ? ${k} then t.${k} else defaults.${k};
      s = x: if x == true || x == false then (if x then "true" else "false") else toString x;
    in
    [
      "-C"
      "opt-level=${s (v "opt-level")}"
    ]
    ++ (debugInfoLines (v "debug"))
    ++ [
      "-C"
      "debug-assertions=${if boolOf (v "debug-assertions") then "yes" else "no"}"
    ]
    ++ [
      "-C"
      "overflow-checks=${if boolOf (v "overflow-checks") then "yes" else "no"}"
    ]
    ++ (lib.optionals (t ? codegen-units) [
      "-C"
      "codegen-units=${s t.codegen-units}"
    ])
    ++ (lib.optionals (t ? lto && t.lto != false && t.lto != "off") [
      "-C"
      "lto=${if t.lto == true || t.lto == "fat" then "yes" else s t.lto}"
    ])
    ++ (lib.optionals (t ? panic && t.panic != "unwind") [
      "-C"
      "panic=${s t.panic}"
    ])
    ++ (lib.optionals (t ? strip && t.strip != false) [
      "-C"
      "strip=${s t.strip}"
    ])
    ++ (lib.optionals (t ? rpath && t.rpath == true) [
      "-C"
      "rpath=yes"
    ]);
in
{
  inherit featureLines profileTokens;

  # Build one package (lib/proc-macro/dylib + bin targets) with direct rustc.
  #
  #   externs      [ {name, path} ]  dep rlib/.so paths (--extern + -L)
  #   crateTargets [ { kind name crateType src_path outRel } ]
  #   cfgFlags     list of features (converted to --cfg feature lines)
  #   extraFlags   extra rsp tokens (linker flags, config rustflags, ...)
  #   targetTriple null for host-side builds
  #   directives   "" or path to a build-script directives file
  #   selfLib      extern name of the package's own lib (bin crates) or null
  #   env, nativeBuildInputs, buildInputs  overrides (req 13)
  #
  # srcPath/srcTar: exactly one must be non-null.
  buildCrate =
    {
      pkgs,
      toolRustc,
      pkg,
      edition,
      crateTargets,
      externs ? [ ],
      extraDepDirs ? [ ],
      cfgFlags ? [ ],
      extraFlags ? [ ],
      profileTokens ? [ ],
      targetTriple ? null,
      hostTriple ? "",
      srcPath ? null,
      srcTar ? null,
      capLints ? false,
      directives ? "",
      selfLib ? null,
      env ? { },
      nativeBuildInputs ? [ ],
      buildInputs ? [ ],
      outName,
    }:
    assert
      (srcPath != null) != (srcTar != null)
      || throw "rustnix.buildCrate: exactly one of srcPath/srcTar must be set";

    let
      externLines = lib.concatMap (e: [
        "--extern"
        "${e.name}=${e.path}"
      ]) externs;
      depLibDirs = lib.unique ((map (e: dirOf e.path) externs) ++ extraDepDirs);
      depLFlags = lib.concatMap (d: [
        "-L"
        "dependency=${d}"
      ]) depLibDirs;

      targetsText = lib.concatStringsSep "\n" (
        map (
          t:
          lib.concatStringsSep "\t" [
            t.kind
            t.name
            t.crateType
            t.src_path
            t.outRel
          ]
        ) crateTargets
      );

      # Per (crate, features, profile, flags, triple) — keeps distinct rlibs
      # from colliding when a crate is built with different feature sets.
      metaHash = builtins.hashString "sha256" (
        lib.concatStringsSep "//" [
          pkg.id
          (lib.concatStringsSep "," cfgFlags)
          (lib.concatStringsSep "," (profileTokens ++ extraFlags))
          (if targetTriple == null then "" else targetTriple)
        ]
      );

      commonTokens = [
        "--edition"
        edition
      ]
      ++ (lib.optionals capLints [
        "--cap-lints"
        "allow"
      ])
      ++ (featureLines cfgFlags)
      ++ [
        "-C"
        "metadata=${metaHash}"
      ]
      ++ extraFlags
      ++ externLines
      ++ depLFlags;

      commonText = lib.concatStringsSep "\n" commonTokens;
      profileText = lib.concatStringsSep "\n" profileTokens;

      # CARGO_PKG_* at compile time (serde_derive & co use env!()/option_env!)
      vMain = lib.elemAt (lib.splitString "-" pkg.version) 0;
      vParts = lib.splitString "." vMain;
      vPatchRaw = if lib.length vParts > 2 then lib.elemAt vParts 2 else "0";
      vPatchMatch = builtins.match "([0-9]+).*" vPatchRaw;
      pkgEnv = {
        CARGO_PKG_NAME = pkg.name;
        CARGO_CRATE_NAME = lib.toUpper (lib.replaceStrings [ "-" ] [ "_" ] pkg.name);
        CARGO_PKG_VERSION = pkg.version;
        CARGO_PKG_VERSION_MAJOR = lib.elemAt vParts 0;
        CARGO_PKG_VERSION_MINOR = if lib.length vParts > 1 then lib.elemAt vParts 1 else "0";
        CARGO_PKG_VERSION_PATCH = if vPatchMatch != null then lib.head vPatchMatch else "0";
        CARGO_PKG_VERSION_PRE = lib.concatStringsSep "." (lib.drop 1 (lib.splitString "-" pkg.version));
      };
    in
    pkgs.runCommand "rustnix-${outName}"
      {
        nativeBuildInputs = (
          [
            toolRustc
            pkgs.stdenv.cc
          ]
          ++ nativeBuildInputs
        );
        buildInputs = buildInputs;
        srcPath = if srcPath != null then toString srcPath else "";
        srcTar = if srcTar != null then srcTar else "";
        inherit directives;
        targetTripleAttr = if targetTriple == null then "" else targetTriple;
        selfLibAttr = if selfLib == null then "" else selfLib;
        targetsText = targetsText + "\n";
        commonText = commonText + "\n";
        profileText = profileText + "\n";
        passAsFile = [
          "targetsText"
          "commonText"
          "profileText"
        ];
        NIX_RUSTC_META = lib.strings.substring 0 12 metaHash;
        env = pkgEnv // env;
      }
      (
        lib.strings.concatStrings [
          ''
            set -euo pipefail
          ''
          ''
            source ${./crate-builder.sh}
          ''
        ]
      );
}

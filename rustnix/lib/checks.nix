# Per-crate check variants (req 6): test, clippy, nextest.
#
# All variants consume the same dep rlibs as `out` (minimal rebuilds):
#   test    — compiles each test target with `--test` (dev deps included in
#             the rsp fragment) and runs the produced binaries;
#   clippy  — buildCrate with clippy-driver as the compiler (rustc drop-in);
#   nextest — offline cargo-nextest run on a synthetic workspace with all
#             registry sources vendored from their checksummed tarballs.
#
# Response files follow rustc's @file format: one complete argument per line.
{ lib }:

let
  # static builders (handlers read env only)
  crateBuilder = ./crate-builder.sh;
  testBuilder = ./test-builder.sh;

  externLines =
    externs:
    lib.concatMap (e: [
      "--extern"
      "${e.name}=${e.path}"
    ]) externs;

  # (pkg.targets -> test specs): lib/bin tested in place, [[test]] 1:1;
  # rustc crate names cannot contain dashes
  testSpecs =
    pkg:
    lib.unique (
      lib.concatMap (
        t:
        let
          nm = lib.replaceStrings [ "-" ] [ "_" ] t.name;
        in
        if lib.elem "test" t.kind then
          [
            {
              name = nm;
              src = t.src_path;
            }
          ]
        else if lib.elem "lib" t.kind then
          [
            {
              name = nm + "_lib_test";
              src = t.src_path;
            }
          ]
        else if lib.elem "bin" t.kind then
          [
            {
              name = nm;
              src = t.src_path;
            }
          ]
        else
          [ ]
      ) pkg.targets
    );
in

{
  inherit externLines testSpecs;

  # ---- test ---------------------------------------------------------------
  test =
    {
      pkgs,
      toolRustc,
      pkg,
      edition,
      cfgFlags ? [ ], # feature names (same as the out build)
      profileTokens ? [ ],
      extraFlags ? [ ],
      targetTriple ? null,
      srcPath ? null,
      srcTar ? null,
      capLints ? false,
      externs ? [ ],
      externsDev ? [ ],
      extraDepDirs ? [ ],
      directives ? "",
      nativeBuildInputs ? [ ],
      buildInputs ? [ ],
      env ? { },
    }:
    let
      specsText = lib.concatStringsSep "\n" (
        map (
          s:
          lib.concatStringsSep "\t" [
            s.name
            s.src
          ]
        ) (testSpecs pkg)
      );

      devDirs = lib.unique ((map (e: dirOf e.path) externsDev) ++ extraDepDirs);
      extraCommon =
        (externLines externsDev)
        ++ (lib.concatMap (d: [
          "-L"
          "dependency=${d}"
        ]) devDirs);

      commonTokens = [
        "--edition"
        edition
      ]
      ++ (lib.concatMap (f: [
        "--cfg"
        ''feature="${f}"''
      ]) cfgFlags)
      ++ extraFlags;
    in
    pkgs.runCommand "rustnix-${pkg.name}-${pkg.version}-test"
      {
        nativeBuildInputs = [
          toolRustc
          pkgs.stdenv.cc
        ]
        ++ nativeBuildInputs;
        buildInputs = buildInputs;
        srcPath = if srcPath != null then toString srcPath else "";
        srcTar = if srcTar != null then srcTar else "";
        inherit directives specsText;
        targetTripleAttr = if targetTriple == null then "" else targetTriple;
        commonText = lib.concatStringsSep "\n" commonTokens + "\n";
        extraCommonText = lib.concatStringsSep "\n" extraCommon + "\n";
        profileText = lib.concatStringsSep "\n" profileTokens + "\n";
        passAsFile = [
          "specsText"
          "commonText"
          "extraCommonText"
          "profileText"
        ];
        env = env // {
          CARGO_PKG_NAME = pkg.name;
          CARGO_PKG_VERSION = pkg.version;
        };
      }
      (
        lib.strings.concatStrings [
          ''
            set -euo pipefail
          ''
          ''
            source ${testBuilder};
          ''
        ]
      );

  # ---- clippy ---------------------------------------------------------------
  # Runs clippy-driver over every lib/bin/proc-macro target with the same
  # rsp fragments as the out build (metadata-only emission).
  clippy =
    {
      pkgs,
      pkg,
      clippyDrv,
      edition,
      cfgFlags ? [ ],
      profileTokens ? [ ],
      extraFlags ? [ ],
      targetTriple ? null,
      hostTriple ? "",
      srcPath ? null,
      srcTar ? null,
      capLints ? false,
      externs ? [ ],
      extraDepDirs ? [ ],
      selfExtern ? null,
      directives ? "",
      env ? { },
      nativeBuildInputs ? [ ],
      buildInputs ? [ ],
      outName ? "${pkg.name}-${pkg.version}-clippy",
    }:
    if clippyDrv == null then
      throw "rustnix: clippy check requested but the toolchain has no clippy"
    else
      let
        targets = lib.concatMap (
          t:
          if lib.elem "lib" t.kind then
            [
              {
                kind = "lib";
                name = lib.replaceStrings [ "-" ] [ "_" ] t.name;
                crateType = "lib";
                src = t.src_path;
                rel = "lib/lib${t.name}.rmeta";
              }
            ]
          else if lib.elem "proc-macro" t.kind then
            [
              {
                kind = "proc-macro";
                name = lib.replaceStrings [ "-" ] [ "_" ] t.name;
                crateType = "proc-macro";
                src = t.src_path;
                rel = "lib/lib${t.name}.so";
              }
            ]
          else if lib.elem "bin" t.kind then
            [
              {
                kind = "bin";
                name = lib.replaceStrings [ "-" ] [ "_" ] t.name;
                crateType = "bin";
                src = t.src_path;
                rel = "bin/${t.name}";
              }
            ]
          else
            [ ]
        ) pkg.targets;
      in
      if targets == [ ] then
        throw "rustnix: '${pkg.name}' has no lib/bin/proc-macro targets to clippy"
      else
        pkgs.runCommand "rustnix-${outName}"
          {
            nativeBuildInputs = [ clippyDrv ] ++ nativeBuildInputs;
            buildInputs = buildInputs;
            srcPath = if srcPath != null then toString srcPath else "";
            srcTar = if srcTar != null then srcTar else "";
            inherit directives;
            targetTripleAttr = if targetTriple == null then "" else targetTriple;
            COMPILER = "clippy-driver";
            # bins reference the package's own lib (from the out drv)
            OWN_LIB_ARG =
              if selfExtern != null then "--extern\n" + selfExtern.name + "=" + selfExtern.path else "";
            commonText =
              lib.concatStringsSep "\n" (
                [
                  "--edition"
                  edition
                ]
                ++ (lib.optionals capLints [
                  "--cap-lints"
                  "allow"
                ])
                ++ (lib.concatMap (f: [
                  "--cfg"
                  ''feature="${f}"''
                ]) cfgFlags)
                ++ [ "--emit=metadata" ]
                ++ extraFlags
                ++ externLines externs
                ++ (lib.concatMap (d: [
                  "-L"
                  "dependency=${d}"
                ]) (lib.unique ((map (e: dirOf e.path) externs) ++ extraDepDirs)))
              )
              + "\n";
            profileText = lib.concatStringsSep "\n" profileTokens + "\n";
            targetsText =
              lib.concatStringsSep "\n" (
                map (
                  t:
                  lib.concatStringsSep "\t" [
                    t.kind
                    t.name
                    t.crateType
                    t.src
                    t.rel
                  ]
                ) targets
              )
              + "\n";
            passAsFile = [
              "commonText"
              "profileText"
              "targetsText"
            ];
            env = env // {
              CARGO_PKG_NAME = pkg.name;
              CARGO_PKG_VERSION = pkg.version;
            };
          }
          ''
            set -euo pipefail
            source ${crateBuilder}
            mkdir -p "$out"
            touch "$out/success"
          '';

  # ---- nextest ---------------------------------------------------------------
  # Runs cargo-nextest offline in a synthetic workspace: cleaned root
  # sources + every registry crate unpacked into a directory-source vendored
  # tree with its checksum recorded. Compiles/links against the real
  # toolchain; output marker on success.
  nextest =
    {
      pkgs,
      toolchainRec,
      pkg,
      cleanedRoot,
      vendorTars,
    }:
    let
      vendorScript = lib.concatStrings (
        map (
          {
            name,
            version,
            tar,
            checksum,
          }:
          ''
            vdir="$w/vendor/${name}-${version}"
            mkdir -p "$vdir"
            tar -xzf ${tar} -C "$vdir" --strip-components=1
            printf '{"files":{},"package":"%s"}' '${checksum}' > "$vdir/.cargo-checksum.json"
          ''
        ) vendorTars
      );
    in
    pkgs.runCommand "rustnix-${pkg.name}-${pkg.version}-nextest"
      {
        nativeBuildInputs = [
          toolchainRec.rustc
          toolchainRec.cargo
          pkgs.cargo-nextest
          pkgs.coreutils
          pkgs.bash
          pkgs.stdenv.cc
        ];
        CARGO_HOME = "$NIX_BUILD_TOP/cargo-home";
      }
      ''
        set -euo pipefail
        export PATH="${toolchainRec.rustc}/bin:${toolchainRec.cargo}/bin:${pkgs.cargo-nextest}/bin:$PATH"
        export CARGO_NET_OFFLINE=true
        w="$NIX_BUILD_TOP/ws"
        mkdir -p "$w"
        cp -rL ${cleanedRoot}/. "$w/"
        cd "$w"
        ${vendorScript}
        mkdir -p .cargo
        printf '[source.crates-io]\nreplace-with = "vendored-sources"\n\n[source.vendored-sources]\ndirectory = "vendor"\n' > .cargo/config.toml
        cargo-nextest nextest run --offline --workspace --no-fail-fast
        mkdir -p "$out"
        touch "$out/success"
      '';
}

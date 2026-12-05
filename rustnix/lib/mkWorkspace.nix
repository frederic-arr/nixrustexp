# Workspace orchestration: loads the scanned artifact, checks freshness,
# builds the per-crate derivation graph (one derivation per
# (crate, version, feature-set, target) via a fixpoint over the resolve
# nodes), wires build scripts, checks, overrides, and exposes only
# workspace members.

{
  lib,
  fingerprint,
  graph,
  crateModule,
  buildScriptModule,
  checksModule,
  sourceModule,
  cfgModule,
  toolchainModule,
}:

rec {
  mkWorkspace =
    {
      pkgs,
      root,
      toolchain ? null,
      profile ? "release",
      features ? { },
      overrides ? { },
      sourceFilter ? null,
      hostWorkspace ? null,
      # clippy-only rustc tokens (the analogue of `cargo clippy -- ...`):
      # e.g. clippyArgs = [ "-D" "warnings" ]; to fail on warnings.
      # Applied only to the clippy check, never to out/test builds.
      clippyArgs ? [ ],
      __isHostInstance ? false,
    }:
    lib.fix (
      self:
      let
        # ---- artifact + freshness (always enforced at eval) ---------------
        g = graph.load {
          tree = root;
          fresh = fingerprint.checkFresh;
        };

        # ---- toolchains: target (from pkgs) and host chain ---------------
        isCross = pkgs.stdenv.hostPlatform.config != pkgs.buildPlatform.config;
        # The rustc that RUNS the target build must execute on the build
        # host; for cross pkgs that is the build-side toolchain (cross std
        # included per nixpkgs convention).
        tc =
          if toolchain != null then
            toolchain
          else if isCross then
            toolchainModule.fromPkgs pkgs.buildPackages
          else
            toolchainModule.fromPkgs pkgs;
        hostTc =
          if hostWorkspace != null then
            hostWorkspace.__tc
          else if __isHostInstance then
            tc
          else
            toolchainModule.fromPkgs pkgs.buildPackages;

        targetTriple = pkgs.stdenv.hostPlatform.config;
        hostTriple = pkgs.buildPackages.stdenv.hostPlatform.config;

        # On the host side, dependencies build against the host instance
        # (native build; for cross builds an explicitly-passed
        # hostWorkspace).
        # The instance that proc-macros / build-deps / build scripts build
        # against. For native builds that is this workspace itself; for
        # cross builds either an explicitly-passed hostWorkspace or an
        # internally-built host instance (native pkgs, same root/args).
        hostInst =
          if hostWorkspace != null then
            hostWorkspace
          else if !isCross then
            self
          else
            mkWorkspace {
              pkgs = pkgs.buildPackages;
              inherit
                root
                profile
                features
                overrides
                sourceFilter
                ;
              __isHostInstance = true;
            };

        # ---- platform descriptors for cfg matching ------------------------
        cfgPlatformTarget = cfgModule.platformFromTriple targetTriple;
        cfgPlatformHost = cfgModule.platformFromTriple hostTriple;

        # ---- profile flags --------------------------------------------------
        profileTable = g.profiles.${profile} or { };
        profileTokenLines = crateModule.profileTokens profile g.profiles;
        optLevelFor =
          let
            v =
              if profileTable ? opt-level then
                profileTable.opt-level
              else if profile == "release" then
                "3"
              else
                "0";
          in
          toString v;
        debugFor =
          let
            v =
              if profileTable ? debug then
                profileTable.debug
              else if profile == "release" then
                "0"
              else
                "2";
          in
          !(v == "0" || v == false || v == "none");
        # Basic cross linker for bins (rustc needs a C linker matching the
        # target); the wrapped pkgsCross cc provides headers/sysroot.
        crossLinkerFlags = lib.optionals isCross [
          "-C"
          "linker=${pkgs.stdenv.cc}/bin/${pkgs.stdenv.cc.targetPrefix}cc"
        ];

        # ---- overrides (req 13; layered over scanner-derived defaults) ----
        ovr = pname: overrides.${pname} or { };
        userEnv = pname: (ovr pname).env or { };
        userNBI = pname: (ovr pname).nativeBuildInputs or [ ];
        userBI = pname: (ovr pname).buildInputs or [ ];
        userFeatures = pname: lib.unique ((features.${pname} or [ ]) ++ ((ovr pname).features or [ ]));
        userRustFlags = pname: (ovr pname).extraRustFlags or [ ];

        # ---- sources --------------------------------------------------------
        sanitize = lib.replaceStrings [ "-" ] [ "_" ];

        registryTar =
          p:
          if p.checksum == null then
            throw "rustnix: registry crate '${p.name} ${p.version}' has no checksum in rustnix.json; git deps are out of scope"
          else
            pkgs.fetchurl {
              url = "https://crates.io/api/v1/crates/${p.name}/${p.version}/download";
              sha256 = "sha256:${p.checksum}";
            };

        memberSrc =
          p:
          let
            mdir = dirOf p.manifest_path;
          in
          sourceModule.memberSrc {
            inherit root;
            subDir = mdir;
            userFilter = sourceFilter;
          };

        # ---- target/extern graph --------------------------------------------
        libLike = t: lib.elem "lib" t.kind || lib.elem "proc-macro" t.kind || lib.elem "dylib" t.kind;

        soOrRlib = t: if lib.elem "proc-macro" t.kind || lib.elem "dylib" t.kind then ".so" else ".rlib";

        mkTarget =
          t:
          let
            k = lib.head t.kind;
            nm = sanitize t.name;
          in
          if libLike t then
            {
              kind = k;
              name = nm;
              crateType = if k == "lib" then "lib" else k;
              src_path = t.src_path;
              outRel = "lib/lib${nm}${soOrRlib t}";
            }
          else if k == "bin" then
            {
              kind = "bin";
              name = nm;
              crateType = "bin";
              src_path = t.src_path;
              outRel = "bin/${t.name}";
            }
          else
            [ ];
        buildTargets = p: lib.concatMap (t: lib.toList (mkTarget t)) p.targets;

        selfLibName =
          p:
          let
            libT = g.libTargetsOf p;
          in
          if libT == [ ] then null else sanitize (lib.head libT).name;

        forHost = d: d.kind == "build" || (g.isProcMacro (g.packageById d.pkg));

        depsFor =
          p: kinds:
          lib.filter (
            d:
            lib.elem d.kind kinds
            && cfgModule.matchesTarget (if forHost d then cfgPlatformHost else cfgPlatformTarget) d.target_cfg
          ) (g.depsOf p.id);

        # One record per (name, pkg): multiple kinds on the same dep resolve
        # to the same package (cargo unifies them).
        dedupeDeps =
          recs:
          lib.foldl' (
            acc: d: if lib.any (e: e.name == d.name && e.pkg == d.pkg) acc then acc else acc ++ [ d ]
          ) [ ] recs;

        # Transitive closure over a given dep-kind edge set, sorted ids.
        # (rustc resolves transitive rlibs recorded in dep metadata via -L
        # search dirs; cargo gets the same effect from one shared deps/ dir.)
        closureOf =
          kindEdges: ids:
          let
            step =
              seen: frontier:
              let
                next = lib.filter (q: !lib.elem q (seen ++ frontier)) (
                  lib.unique (
                    lib.concatMap (q: map (d: d.pkg) (lib.filter (d: lib.elem d.kind kindEdges) (g.depsOf q))) frontier
                  )
                );
              in
              if next == [ ] then seen ++ frontier else step (seen ++ frontier) next;
          in
          lib.sort (a: b: a < b) (step [ ] ids);

        # Target-side rsp: --extern for direct deps; -L for the transitive
        # normal-edge closure (self excluded: a derivation must not depend
        # on its own output).
        targetDirsFor =
          id: map (q: "${self.__outs.${q}}/lib") (lib.filter (q: q != id) (closureOf [ "normal" ] [ id ]));

        hostDirsFor = id: map (q: "${hostInst.__outs.${q}}/lib") (closureOf [ "build" "normal" ] [ id ]);

        externsFor =
          p: kinds:
          lib.concatMap (
            d:
            let
              depPkg = g.packageById d.pkg;
              libT = g.libTargetOf depPkg;
              nm = sanitize libT.name;
              inst = if forHost d then hostInst.__outs else self.__outs;
            in
            [
              {
                name = d.name;
                path = "${inst.${d.pkg}}/lib/lib${nm}${soOrRlib libT}";
              }
            ]
          ) (dedupeDeps (depsFor p kinds));

        # transitive -L dirs: target side for the crate's normal-edge closure
        transitiveDirsFor = p: lib.unique (targetDirsFor p.id);

        # ---- build script compile + run --------------------------------------
        bsRunFor =
          p: feats:
          let
            bsT = lib.head (g.buildScriptTargetsOf p);
            scriptDrv = crateModule.buildCrate {
              pkgs = pkgs.buildPackages;
              toolRustc = hostTc.rustc;
              pkg = p;
              edition = bsT.edition;
              crateTargets = [
                {
                  kind = "custom-build";
                  name = sanitize bsT.name;
                  crateType = "bin";
                  src_path = bsT.src_path;
                  outRel = "bin/${bsT.name}";
                }
              ];
              externs = externsFor p [ "build" ];
              # script's dep closure resolves against the host instance
              extraDepDirs = lib.unique (
                map (q: "${hostInst.__outs.${q}}/lib") (
                  lib.filter (q: q != p.id) (closureOf [ "build" "normal" ] [ p.id ])
                )
              );
              cfgFlags = feats;
              extraFlags = userRustFlags p.name ++ g.rustflags;
              profileTokens = profileTokenLines;
              targetTriple = null;
              inherit hostTriple;
              srcPath = if p.source == null then memberSrc p else null;
              srcTar = if p.source != null then registryTar p else null;
              capLints = p.source != null;
              env = userEnv p.name;
              nativeBuildInputs = userNBI p.name;
              buildInputs = userBI p.name;
              outName = "${p.name}-${p.version}-buildscript";
            };
          in
          buildScriptModule.run {
            pkgs = pkgs.buildPackages;
            scriptPath = "${scriptDrv}/bin/${bsT.name}";
            rustcBin = "${hostTc.rustc}/bin/rustc";
            cargoBin = "${hostTc.cargo}/bin/cargo";
            srcPath = if p.source == null then memberSrc p else null;
            srcTar = if p.source != null then registryTar p else null;
            pkg = p;
            features = feats;
            profile = profile;
            optLevel = optLevelFor;
            debug = debugFor;
            inherit targetTriple hostTriple;
            platform = cfgPlatformTarget;
            env = userEnv p.name;
            nativeBuildInputs = userNBI p.name;
            buildInputs = userBI p.name;
          };

        # ---- per-crate out derivation -----------------------------------------
        outFor =
          p: extraFeatures:
          let
            feats = lib.unique ((g.resolvedFeatures p.id) ++ userFeatures p.name ++ extraFeatures);
            hasBS = g.hasBuildScript p;
            bsRun = if hasBS then bsRunFor p feats else null;
            bins = lib.filter (t: lib.elem "bin" t.kind) p.targets;
            ownLib = selfLibName p;
            featHash = builtins.substring 0 12 (
              builtins.hashString "sha256" (
                lib.concatStringsSep "," (
                  feats
                  ++ [
                    targetTriple
                    profile
                  ]
                )
              )
            );
          in
          crateModule.buildCrate {
            pkgs = pkgs;
            toolRustc = tc.rustc;
            pkg = p;
            edition = p.edition;
            crateTargets = buildTargets p;
            externs = externsFor p [ "normal" ];
            extraDepDirs = transitiveDirsFor p;
            cfgFlags = feats;
            extraFlags = userRustFlags p.name ++ g.rustflags ++ crossLinkerFlags;
            profileTokens = profileTokenLines;
            inherit targetTriple hostTriple;
            srcPath = if p.source == null then memberSrc p else null;
            srcTar = if p.source != null then registryTar p else null;
            capLints = p.source != null;
            directives = if hasBS then "${bsRun}/directives" else "";
            selfLib = if bins != [ ] then ownLib else null;
            env = userEnv p.name // (if bsRun != null then { OUT_DIR = "${bsRun}/out"; } else { });
            nativeBuildInputs = userNBI p.name;
            buildInputs = userBI p.name;
            outName = "${p.name}-${p.version}-${featHash}";
          };

        # Proc-macro crates never compile on the target side: cargo always
        # builds them with the host toolchain (forHost/externs route them to
        # the host instance). In cross target instances they become stubs so
        # the graph closes without a bogus --target compile.
        isHostOnly = p: g.isProcMacro p;
        __outs = lib.listToAttrs (
          map (
            p:
            lib.nameValuePair p.id (
              if isCross && !__isHostInstance && isHostOnly p then
                pkgs.runCommand "rustnix-${p.name}-${p.version}-host-only" { } "touch $out"
              else
                outFor p [ ]
            )
          ) g.packages
        );

        # ---- checks ------------------------------------------------------------
        checkCommon =
          p: feats:
          let
            allFeats = lib.unique ((g.resolvedFeatures p.id) ++ userFeatures p.name ++ feats);
            hasBS = g.hasBuildScript p;
            bsRun = if hasBS then bsRunFor p allFeats else null;
          in
          {
            toolRustc = tc.rustc;
            pkg = p;
            edition = p.edition;
            cfgFlags = allFeats;
            profileTokens = profileTokenLines;
            extraFlags = userRustFlags p.name ++ g.rustflags ++ crossLinkerFlags;
            # normal-edge closure dirs, plus the dev-dep dirs the test
            # variant appends via externsDev
            extraDepDirs = transitiveDirsFor p;
            inherit targetTriple;
            srcPath = if p.source == null then memberSrc p else null;
            srcTar = if p.source != null then registryTar p else null;
            capLints = p.source != null;
            externs = externsFor p [ "normal" ];
            directives = if hasBS then "${bsRun}/directives" else "";
            env = userEnv p.name // (if bsRun != null then { OUT_DIR = "${bsRun}/out"; } else { });
            nativeBuildInputs = userNBI p.name;
            buildInputs = userBI p.name;
          };

        # ---- member exposure (req 9) --------------------------------------------
        memberVariant =
          p:
          let
            vendorTars = map (q: {
              inherit (q) name version checksum;
              tar = registryTar q;
            }) (lib.filter (q: q.source != null) g.packages);
          in
          {
            out = __outs.${p.id};
            withFeatures = fs: outFor p fs;
            check = checksModule.clippy (
              (builtins.removeAttrs (checkCommon p [ ]) [ "toolRustc" ])
              // {
                inherit pkgs hostTriple;
                clippyDrv = tc.clippy;
                extraFlags = (checkCommon p [ ]).extraFlags ++ clippyArgs;
                selfExtern =
                  let
                    ol = selfLibName p;
                  in
                  if ol != null && lib.hasAttr p.id __outs then
                    {
                      name = ol;
                      path = "${__outs.${p.id}}/lib/lib${ol}.rlib";
                    }
                  else
                    null;
              }
            );
            test = checksModule.test (
              checkCommon p [ ]
              // {
                externsDev = externsFor p [ "dev" ];
              }
              // {
                inherit pkgs;
              }
            );
            nextest = checksModule.nextest {
              inherit pkgs;
              toolchainRec = tc;
              pkg = p;
              cleanedRoot = sourceModule.workspaceSrc {
                inherit root;
                userFilter = sourceFilter;
                memberDirs = map (
                  q: lib.filter (c: c != "" && c != ".") (lib.splitString "/" (dirOf q.manifest_path))
                ) (lib.filter (q: q.source == null) g.packages);
              };
              inherit vendorTars;
            };
          };

        crates = lib.listToAttrs (map (p: lib.nameValuePair p.name (memberVariant p)) g.members);

        # workspace aggregates (phase 7): thin derivations depending on the
        # per-member check derivations — no repeated compilation.
        depsToAggregate =
          kind: get:
          pkgs.runCommand "rustnix-workspace-${kind}" { } (
            lib.concatStrings (
              lib.concatMap (p: [
                ''echo "member ok: ${p.name}" >&2\n''
                "test -e ${get p} || test -d ${get p}\n"
              ]) g.members
            )
            + "mkdir $out && echo ok > $out/status"
          );

        workspace = {
          inherit (g) members;
          test = depsToAggregate "test" (p: crates.${p.name}.test);
          clippy = depsToAggregate "clippy" (p: crates.${p.name}.check);
          nextest = depsToAggregate "nextest" (p: crates.${p.name}.nextest);
        };
      in
      {
        graph = g;
        __tc = tc;
        __outs = __outs;
        __externsFor = externsFor;
        __dirsFor = p: targetDirsFor p.id;
        crates = crates;
        workspace = workspace;
      }
    );
}

# Build script support: the script itself is compiled like any other crate
# (host toolchain, separate derivation); this module handles the RUN phase
# and directive capture (req 14). Directives land in a machine-readable
# file the consuming crate build reads at build time (never at eval — no IFD).
#
# Directive file format (tab-separated, payloads base64-encoded so spaces
# and newlines survive):
#   cfg<TAB><b64 NAME>
#   env<TAB>KEY<TAB><b64 VALUE>
#   lsearch<TAB>KIND<TAB><b64 PATH>
#   llib<TAB>KIND<TAB>NAME
#   flags<TAB><b64 ARGS>

{ lib }:

{
  # Execute a compiled build script with cargo-compatible env (req 14:
  # OUT_DIR, CARGO_PKG_*, TARGET, HOST, NUM_JOBS, ...) and capture its
  # `cargo:` directives into $out/directives. OUT_DIR contents (generated
  # code, native libs to link against) are preserved under $out/out.
  run =
    {
      pkgs,
      scriptPath,
      rustcBin,
      cargoBin,
      srcPath,
      srcTar,
      pkg,
      features,
      profile,
      optLevel,
      debug,
      targetTriple,
      hostTriple,
      platform,
      env ? { },
      nativeBuildInputs ? [ ],
      buildInputs ? [ ],
    }:
    let
      cfgFlag = b: if b then "1" else "";
      # CARGO_PKG_VERSION_* fields as cargo exports them
      vMain = lib.elemAt (lib.splitString "-" pkg.version) 0;
      vParts = lib.splitString "." vMain;
      vMajor = lib.elemAt vParts 0;
      vMinor = if lib.length vParts > 1 then lib.elemAt vParts 1 else "0";
      vPatchRaw = if lib.length vParts > 2 then lib.elemAt vParts 2 else "0";
      m = builtins.match "([0-9]+).*" vPatchRaw;
      vPatch = if m != null then lib.head m else "0";
      vPre = lib.drop 1 (lib.splitString "-" pkg.version);

      perFeature = f: "export CARGO_FEATURE_${lib.toUpper (lib.replaceStrings [ "-" ] [ "_" ] f)}=1";
      featureExports = lib.concatMapStringsSep "\n" perFeature (lib.unique features);

      baseEnvExports = lib.concatStringsSep "\n" [
        "export TARGET=${lib.strings.escapeShellArg targetTriple}"
        "export HOST=${lib.strings.escapeShellArg hostTriple}"
        "export RUSTC=${lib.escapeShellArg rustcBin}"
        "export CARGO=${lib.escapeShellArg cargoBin}"
        "export CARGO_PKG_NAME=${lib.strings.escapeShellArg pkg.name}"
        "export CARGO_CRATE_NAME=${lib.strings.escapeShellArg (lib.toUpper (lib.strings.sanitizeDerivationName pkg.name))}"
        "export CARGO_PKG_VERSION=${lib.strings.escapeShellArg pkg.version}"
        "export CARGO_PKG_VERSION_MAJOR=${vMajor}"
        "export CARGO_PKG_VERSION_MINOR=${vMinor}"
        "export CARGO_PKG_VERSION_PATCH=${vPatch}"
        "export CARGO_PKG_VERSION_PRE=${lib.strings.escapeShellArg (lib.concatStringsSep "." vPre)}"
        "export CARGO_CFG_TARGET_ARCH=${lib.strings.escapeShellArg platform.arch}"
        "export CARGO_CFG_TARGET_OS=${lib.strings.escapeShellArg platform.os}"
        "export CARGO_CFG_TARGET_ENV=${lib.strings.escapeShellArg platform.env}"
        "export CARGO_CFG_TARGET_FAMILY=${lib.strings.escapeShellArg platform.family}"
        "export CARGO_CFG_TARGET_VENDOR=${lib.strings.escapeShellArg platform.vendor}"
        "export CARGO_CFG_TARGET_POINTER_WIDTH=${toString platform.pointerWidth}"
        "export CARGO_CFG_TARGET_ENDIAN=${lib.strings.escapeShellArg platform.endian}"
        "export CARGO_CFG_UNIX=${cfgFlag platform.unix}"
        "export CARGO_CFG_WINDOWS=${cfgFlag platform.windows}"
        "export NUM_JOBS=$NIX_BUILD_CORES"
        "export OPT_LEVEL=${lib.strings.escapeShellArg (toString optLevel)}"
        "export DEBUG=${if debug then "true" else "false"}"
        "export PROFILE=${if profile == "release" then "release" else "dev"}"
        "export OUT_DIR=\"$out/out\""
        "export CARGO_MANIFEST_DIR=\"$(pwd)\""
      ];

      # User env overrides applied on top (req 13: overrides.*.env applies
      # to the crate and its build script).
      envExports = lib.concatMapStringsSep "\n" (
        k: "export ${lib.strings.escapeShellArg k}=${lib.strings.escapeShellArg (toString env.${k})}"
      ) (lib.attrNames env);
      envSetupFile = pkgs.writeText "rustnix-env-${pkg.name}" ''
        ${baseEnvExports}
        ${featureExports}
        ${envExports}
      '';
    in
    pkgs.runCommand "rustnix-build-script-${pkg.name}-${pkg.version}"
      {
        nativeBuildInputs = nativeBuildInputs ++ [
          pkgs.coreutils
          pkgs.gnugrep
        ];
        buildInputs = buildInputs;
        srcPath = if srcPath != null then toString srcPath else "";
        srcTar = if srcTar != null then srcTar else "";
        script = scriptPath;
        envSetup = envSetupFile;
      }
      ''
        set -euo pipefail

        if [[ -n "$srcTar" ]]; then
          workdir="$NIX_BUILD_TOP/src"
          mkdir -p "$workdir"
          tar -xzf "$srcTar" -C "$workdir" --strip-components=1
          cd "$workdir"
        else
          workdir="$NIX_BUILD_TOP/src"
          mkdir -p "$workdir"
          cp -rL "$srcPath"/. "$workdir"/
          chmod -R u+w "$workdir"
          cd "$workdir"
        fi

        mkdir -p "$out/out"
        source "$envSetup"

        cp "$script" ./rustnix-build
        chmod +x ./rustnix-build

        ./rustnix-build > "$NIX_BUILD_TOP/raw" 2> "$NIX_BUILD_TOP/err" || {
          status=$?
          cat "$NIX_BUILD_TOP/err" >&2
          exit "$status"
        }
        cat "$NIX_BUILD_TOP/err" >&2

        touch "$out/directives"
        while IFS= read -r line; do
          case "$line" in
            cargo:*) ;;
            *) continue ;;
          esac
          payload="''${line#"cargo:"}"
          key="''${payload%%=*}"
          case "$key" in
            rustc-cfg)
              printf 'cfg\t%s\n' "$(printf '%s' "''${payload#*=}" | base64 -w0)" >> "$out/directives"
              ;;
            rustc-env)
              kv="''${payload#*=}"
              printf 'env\t%s\t%s\n' "''${kv%%=*}" "$(printf '%s' "''${kv#*=}" | base64 -w0)" >> "$out/directives"
              ;;
            rustc-link-search)
              kv="''${payload#*=}"
              if [[ "$kv" == *=* ]]; then
                printf 'lsearch\t%s\t%s\n' "''${kv%%=*}" "$(printf '%s' "''${kv#*=}" | base64 -w0)" >> "$out/directives"
              else
                printf 'lsearch\t%s\t%s\n' native "$(printf '%s' "$kv" | base64 -w0)" >> "$out/directives"
              fi
              ;;
            rustc-link-lib)
              kv="''${payload#*=}"
              if [[ "$kv" == *=* ]]; then
                printf 'llib\t%s\t%s\n' "''${kv%%=*}" "''${kv#*=}" >> "$out/directives"
              else
                printf 'llib\t%s\t%s\n' static "$kv" >> "$out/directives"
              fi
              ;;
            rustc-flags)
              printf 'flags\t%s\n' "$(printf '%s' "''${payload#*=}" | base64 -w0)" >> "$out/directives"
              ;;
            rerun-if|rerun-if-changed|rerun-if-env-changed|rerun-if-process-changed|warning|rustc-env-cargo|rustc-check-cfg|check-cfg)
              ;;
            *)
              echo "warning: unsupported build script directive ignored: $line" >&2
              ;;
          esac
        done < "$NIX_BUILD_TOP/raw"
      '';
}

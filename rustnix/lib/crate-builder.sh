# Static builder for rustnix crate derivations. Reads only environment
# variables; no Nix interpolation (all argv data arrives via passAsFile
# files so spaces/tabs in values never need bash quoting).
#
# Env contract (set by lib/crate.nix):
#   commonTextPath    response-file token lines shared by all targets
#   profileTextPath   profile -C tokens, one per line
#   targetsTextPath   one line per target: kind\tname\tcrateType\tsrc\toutRel
#   srcPath           member source dir (empty if srcTar set)
#   srcTar            registry tarball path (empty for member crates)
#   directives        optional build-script directive file path
#   targetTripleAttr  --target value ("" for host builds)
#   selfLibAttr       own-lib extern name for bins ("" if none)
#   out              output; $out/lib holds rlibs/.so, $out/bin bins

set -euo pipefail
export SOURCE_DATE_EPOCH=1

if [[ -n "${srcTar:-}" ]]; then
  workdir="$NIX_BUILD_TOP/src"
  mkdir -p "$workdir"
  tar -xzf "$srcTar" -C "$workdir" --strip-components=1
  cd "$workdir"
else
  cd "$srcPath"
fi

mkdir -p "$out/lib" "$out/bin"

# --- build-script directives (cfg/env/-L/-l; payloads base64-encoded)
declare -a postArgs=()
POSTARGS_FILE=""
if [[ -n "${directives:-}" ]]; then
  POSTARGS_FILE=$(mktemp)
  while IFS=$'\t' read -r ty a b; do
    [[ -z "${ty:-}" ]] && continue
    case "$ty" in
      cfg)   printf '%s\n%s\n' --cfg "$(printf %s "$a" | base64 -d)" >> "$POSTARGS_FILE" ;;
      env)   export "$a=$(printf %s "$b" | base64 -d)" ;;
      lsearch) printf '%s\n%s\n' -L "$(printf %s "$b" | base64 -d)" >> "$POSTARGS_FILE" ;;
      llib)  printf '%s\n%s\n' -l "$(printf '%s' "$b" | base64 -d)" >> "$POSTARGS_FILE" ;;
      flags) IFS=' ' read -r -a fs <<< "$(printf %s "$b" | base64 -d)"
             for f in "${fs[@]}"; do printf '%s\n' "$f" >> "$POSTARGS_FILE"; done ;;
    esac
  done < "$directives"
fi

# bins may reference the package's own lib (cargo adds this edge)
OWN_LIB_ARGS=""
if [[ -n "${selfLibAttr:-}" ]]; then
  OWN_LIB_ARGS=$(printf '%s\n%s=%s/lib/lib%s.rlib' \
    "--extern" "$selfLibAttr" "$out" "$selfLibAttr")
fi

rsp="$NIX_BUILD_TOP/rustnix-rsp"
while IFS=$'\t' read -r kind name crateType srcRel outRel; do
  [[ -z "$kind" ]] && continue

  # per-target: sysroot proc_macro extern (plain rustc needs it explicitly
  # for --crate-type proc-macro; cargo normally supplies it internally)
  pmArgsFile=""
  if [[ "$crateType" == "proc-macro" ]]; then
    sysroot="$(rustc --print sysroot)"
    ht="${hostTripleAttr:-$(rustc -vV | sed -n 's/^host: //p')}"
    pmrlib=$(find "$sysroot/lib/rustlib/$ht/lib" -maxdepth 1 \
      -name 'libproc_macro-*.rlib' ! -name '*hack*' 2>/dev/null | head -1)
    if [[ -n "$pmrlib" ]]; then
      pmArgsFile=$(mktemp)
      printf -- '--extern\nproc_macro=%s\n' "$pmrlib" > "$pmArgsFile"
    fi
  fi
  {
    echo "--crate-name"
    echo "$name"
    echo "--crate-type"
    echo "$crateType"
    cat "$commonTextPath"
    if [[ -n "${extraCommonPath:-}" && -s "$extraCommonPath" ]]; then
      cat "$extraCommonPath"
  fi
    cat "$profileTextPath"
    if [[ -n "$targetTripleAttr" ]]; then
      echo "--target"
      echo "$targetTripleAttr"
    fi
    if [[ -n "$POSTARGS_FILE" && -s "$POSTARGS_FILE" ]]; then
      cat "$POSTARGS_FILE"
    fi
    if [[ -n "$pmArgsFile" && -s "$pmArgsFile" ]]; then
      cat "$pmArgsFile"
    fi
    if [[ -n "$OWN_LIB_ARGS" && "$kind" == "bin" ]]; then
      echo "$OWN_LIB_ARGS"
    fi
    if [[ -n "${OWN_LIB_ARG:-}" && "$kind" == "bin" ]]; then
      printf '%s\n' "$OWN_LIB_ARG"
    fi
    echo "-o"
    echo "$out/$outRel"
    echo "$srcRel"
  } > "$rsp"
  echo "rustnix ${COMPILER:-rustc}: $crateType $name ($srcRel -> $outRel)" >&2
  "${COMPILER:-rustc}" "@$rsp"
done < "$targetsTextPath"

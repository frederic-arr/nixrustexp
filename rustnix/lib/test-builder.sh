# Static builder for the per-crate `test` check: compiles every test target
# with rustc --test (same dep rlibs as `out` plus dev-deps baked into the
# common rsp fragments), then runs each produced binary.
#
# Env contract (set by lib/checks.nix):
#   commonTextPath    rsp tokens shared with the out build (incl. dev externs)
#   profileTextPath   profile -C tokens
#   specsTextPath     lines of "<crateName>\t<srcRel>"
#   targetTripleAttr  "" or the target triple
#   directives        optional build-script directive file
#   srcPath / srcTar  as in crate-builder.sh
set -euo pipefail
export SOURCE_DATE_EPOCH=1

if [[ -n "${srcTar:-}" ]]; then
  workdir="$NIX_BUILD_TOP/src"
  mkdir -p "$workdir" "$out"
  tar -xzf "$srcTar" -C "$workdir" --strip-components=1
  cd "$workdir"
else
  cd "$srcPath"
  mkdir -p "$out"
fi

# build-script directives (cfg/env/-L/-l), payloads base64-encoded
POSTARGS_FILE=""
if [[ -n "${directives:-}" ]]; then
  POSTARGS_FILE=$(mktemp)
  while IFS=$'\t' read -r ty a b; do
    [[ -z "${ty:-}" ]] && continue
    case "$ty" in
      cfg)   printf '%s\n%s\n' --cfg "$(printf %s "$a" | base64 -d)" >> "$POSTARGS_FILE" ;;
      env)   export "$a=$(printf %s "$b" | base64 -d)" ;;
      lsearch) printf '%s\n%s\n' -L "$(printf %s "$b" | base64 -d)" >> "$POSTARGS_FILE" ;;
      llib)  printf '%s\n%s\n' -l "$(printf %s "$b" | base64 -d)" >> "$POSTARGS_FILE" ;;
      flags) IFS=' ' read -r -a fs <<< "$(printf %s "$b" | base64 -d)"
      for f in "${fs[@]}"; do printf '%s\n' "$f" >> "$POSTARGS_FILE"; done ;;
    esac
  done < "$directives"
fi

mkdir -p "$NIX_BUILD_TOP/bins"
n=0
while IFS=$'\t' read -r name srcRel; do
  [[ -z "${name:-}" ]] && continue
  rsp="$NIX_BUILD_TOP/rsp-$n.rsp"
  {
    echo "--test"
    echo "--crate-name"
    echo "$name"
    cat "$commonTextPath"
    cat "$profileTextPath"
    if [[ -n "$targetTripleAttr" ]]; then
      echo "--target"
      echo "$targetTripleAttr"
    fi
        [[ -n "$POSTARGS_FILE" && -s "$POSTARGS_FILE" ]] && cat "$POSTARGS_FILE"
    echo "-o"
    echo "$NIX_BUILD_TOP/bins/test-$name"
    echo "$srcRel"
  } > "$rsp"
  echo "rustnix: rustc --test $name ($srcRel)" >&2
  rustc "@$rsp"
  n=$((n+1))
done < "$specsTextPath"

if [[ "$n" == 0 ]]; then
  echo "rustnix: warning: no test targets found" >&2
  touch "$out/success"
  exit 0
fi

for b in "$NIX_BUILD_TOP"/bins/*; do
  echo "rustnix: running $(basename "$b")"
  "$b" --test-threads=1
done
touch "$out/success"

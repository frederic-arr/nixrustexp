# rustnix-scan app: runs `cargo metadata --locked` in a workspace root and
# writes `rustnix.json` for the pure-Nix library. No Rust implementation code
# anywhere in rustnix; this is a thin nix-packaged shell script over nixpkgs
# cargo + jq. See lib/fingerprint.nix, which recomputes the fingerprint
# written here at eval time and must agree exactly.
{
  pkgs,
}:

let
  inherit (pkgs) lib;

  jqPrune = pkgs.writeText "rustnix-prune.jq" ''
    (.[0] | del(.target_directory, .build_directory, .metadata, .version)) + .[1]
    | .workspace_root = "."
    | walk(
        if type == "string"
        then
          if . == $ws then "."
          elif startswith($ws + "/") then .[(($ws | length) + 1):]
          else . end
        else . end
      )
  '';
in

pkgs.writeShellScriptBin "rustnix-scan" ''
    set -euo pipefail
    PATH=${
      lib.makeBinPath [
        pkgs.coreutils
        pkgs.findutils
        pkgs.cargo
        pkgs.jq
      ]
    }:$PATH

    usage() {
      cat <<'USAGE'
  usage: nix run .#rustnix-scan -- [OPTIONS] [WORKSPACE_ROOT]

  options:
    -F, --features <spec>     feature spec passed through to cargo metadata (repeatable)
        --all-features        pass --all-features to cargo metadata
        --no-default-features pass --no-default-features to cargo metadata
    -o, --output <file>       output path (default: <root>/rustnix.json)
    -h, --help                print this message
  USAGE
    }

    root="."
    out="rustnix.json"
    declare -a features=()
    all_features=false
    no_default=false

    while [[ $# -gt 0 ]]; do
      case "$1" in
        -F|--features)          features+=("$2"); shift 2 ;;
        --all-features)         all_features=true; shift ;;
        --no-default-features)  no_default=true; shift ;;
        -o|--output)            out="$2"; shift 2 ;;
        -h|--help)              usage; exit 0 ;;
        --locked)               shift ;;  # accepted, always on
        -*)                     echo "error: unknown option: $1" >&2; exit 1 ;;
        *)                      root="$1"; shift ;;
      esac
    done

    cd "$root"
    [[ -f Cargo.toml ]] || { echo "error: no Cargo.toml in $root" >&2; exit 1; }

    # Scan profile string; must match what lib/fingerprint.nix expects.
    profile=default
    if $all_features; then
      profile=all-features
    elif $no_default && (( ''${#features[@]} == 0 )); then
      profile=no-default-features
    elif (( ''${#features[@]} > 0 )); then
      profile=features:$(IFS=,; echo "''${features[*]}")
    fi

    cmd=(cargo metadata --locked --format-version 1)
    $all_features && cmd+=(--all-features)
    $no_default && cmd+=(--no-default-features)
    for f in "''${features[@]}"; do cmd+=(--features "$f"); done

    tmp=$(mktemp -d)
    trap 'rm -rf "$tmp"' EXIT

    if ! "''${cmd[@]}" > "$tmp/meta.json"; then
      echo "error: cargo metadata failed" >&2
      exit 1
    fi
    ws=$(jq -r .workspace_root "$tmp/meta.json")

    # Fingerprint file set: metadata-bearing files anywhere under the root,
    # skipping .git/, target/, node_modules/, plus .cargo config files.
    # Sorted byte-lexicographically to match Nix string ordering.
    files=$(
      {
        find . \
          \( -name .git -o -name target -o -name node_modules \) -prune -o \
          -type f \( -name Cargo.toml -o -name Cargo.lock \
                      -o -name rust-toolchain -o -name rust-toolchain.toml \) \
          -printf '%P\n'
        for cfg in .cargo/config.toml .cargo/config; do
          if [[ -f $cfg ]]; then echo "$cfg"; fi
        done
      } | LC_ALL=C sort -u
    )

    fingerprint=$(
      {
        printf 'rustnix-fingerprint-v1\n'
        printf 'schema\t1\n'
        printf 'profile\t%s\n' "$profile"
        printf '%s\n' "$files" \
          | while IFS= read -r rel; do
              [[ -z $rel ]] && continue
              printf 'file\t%s\n' "$rel"
              printf 'hash\t%s\n' "$(sha256sum "$rel" | cut -d' ' -f1)"
            done
      } | sha256sum | cut -d' ' -f1
    )

    jq -n --arg profile "$profile" --arg fingerprint "$fingerprint" \
          --argjson files "$(jq -R -s 'split("\n") | map(select(length > 0))' <<< "$files")" \
          '{ profile: $profile, fingerprint: $fingerprint, fingerprint_files: $files }' \
          > "$tmp/add.json"

    jq -s -f ${jqPrune} --arg ws "$ws" "$tmp/meta.json" "$tmp/add.json" \
          > "$out"
    echo "info: wrote $(pwd)/$out" >&2
''

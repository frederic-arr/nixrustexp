# rustnix

A pure-Nix flake library that builds cargo workspaces with **one derivation
per crate** — an alternative to cargo2nix/crate2nix. No IFD, no eval-time
network, no Rust implementation code: the library, the scanner app and the
builders are all Nix (plus two small static shell builders).

## Design in one paragraph

At eval time, rustnix reads only flake inputs and files inside the flake
source tree: the committed `example/rustnix.json` artifact (produced by a
human-run `nix run .#rustnix-scan`) plus a pure-Nix recomputation of the
artifact's fingerprint. Each (crate, version, feature-set, target) becomes
one derivation that invokes `rustc` **directly** — cargo never runs at
build time. Deps are consumed via `--extern`/`-L dependency=` from per-crate
rlib outputs; proc-macros and build-dependencies compile on the host
toolchain, so cross-compilation works; build scripts run in a separate
derivation whose `cargo:` directives are captured into a machine-readable
file and applied when the consuming crate builds. Checks (`test`,
`clippy`, `nextest`) reuse the same dep rlibs, so only the leaf derivation
differs.

## Layout

    flake.nix          lib export, packages, apps, devShells, checks, formatter
    lib/default.nix    public library entry
    lib/mkWorkspace.nix  orchestration: graph + toolchains + fixpoint build
    lib/graph.nix      rustnix.json -> normalized model + helpers
    lib/fingerprint.nix  pure-Nix fingerprint recomputation / freshness gate
    lib/toolchain.nix  nixpkgs / rust-overlay adapters
    lib/crate.nix      per-crate rustc derivation
    lib/crate-builder.sh  static bash builder (env contract, rsp files)
    lib/buildScript.nix  build-script run + directive capture
    lib/checks.nix     test / clippy / nextest + workspace aggregates
    lib/source.nix     source filtering
    lib/cfg.nix        cfg-predicate matcher for target-gated deps
    tools/scan/        rustnix-scan app (Nix-packaged shell, jq + cargo)
    example/           virtual workspace demo (catch-all members, proc-macro,
                       build.rs, default-members subset)
    tests/             pure-Nix unit tests (cfg, fingerprint, source, graph)

## Workflow

```bash
nix develop                 # provides cargo, jq, etc.
nix run .#rustnix-scan      # in the workspace root: writes rustnix.json
nix run .#rustnix-scan -- example --all-features
```

The scan writes/updates the committed `rustnix.json` after every change to
`Cargo.toml`, `Cargo.lock`, `rust-toolchain*`, or `.cargo/config*`. Build
profiles map to rustc flags; pass-through scan flags are recorded in the
artifact's `profile` field.

Eval fails with an actionable error when the artifact is stale (new,
removed, or changed metadata files), telling you to re-run the scan. Use
the gate in CI/pre-commit by forcing it at eval:

```bash
nix eval .#lib.x86_64-linux.checkScanFreshFor --apply 'f: f ./example'
```

## Usage

```nix
# flake.nix of a workspace
{
  inputs.rustnix.url = "github:frederic-arr/rustnix";
  outputs = { self, rustnix, nixpkgs, ... }: forAllSystems (system:
    let
      pkgs = nixpkgs.legacyPackages.${system};
      cargo = rustnix.lib.${system}.mkWorkspace {
        inherit pkgs;
        root = ./.;                  # or ./. + "/sub-workspace"
        profile = "release";         # or "dev"
        features = {                 # req 7: per-member extra features
          example-crate = [ "extra" ];
        };
        overrides = {                # req 13: layered over scanner defaults
          example-crate.env = { GEN_OUT = "1"; };
          openssl-sys.nativeBuildInputs = [ pkgs.pkg-config ];
          example-crate.buildInputs = [ pkgs.protobuf ];
        };
      };
    in {
      packages.my-crate = cargo.crates.my-crate.out;   # .withFeatures [ "f" ]
      checks.workspace = cargo.workspace.clippy;       # .test, .nextest
      checks.mine = cargo.crates.my-crate.check;       # .test, .nextest
    });
}
```

Only default workspace members are exposed as `crates.<name>` (transitive
crates are internal, req 9). `crates.<name>.withFeatures [...]` builds a
parallel derivation for a different feature set.

### Clippy strictness

The clippy check (`crates.<m>.check`) accepts clippy-only rustc tokens via
`clippyArgs` — the analogue of the trailing args in
`cargo clippy -- -D warnings` — applied to the clippy check only, never to
out/test builds:

```nix
cargo = rustnix.lib.${system}.mkWorkspace {
  inherit pkgs;
  root = ./.;
  clippyArgs = [ "-D" "warnings" ];   # fail the check on any warning
};
```

Individual lints can be allowed/denied the same way
(`[ "-A" "clippy::too_many_arguments" ]`). Note: cargo's `[lints]` tables
in Cargo.toml are not (yet) consumed — add equivalent `clippyArgs` entries
instead.

## Toolchains (req 8)

```nix
# nixpkgs default
toolchain = null;                                       # pkgs.rustc/cargo

# oxalica rust-overlay: add the overlay, then
toolchain = rustnix.toolchain.fromRustBin
  pkgs.rust-bin.stable."1.90.0".default.override { targets = ["aarch64-unknown-linux-gnu"]; };
```

## Cross-compilation (req 11)

```nix
cargo = rustnix.lib.${system}.mkWorkspace {
  pkgs = pkgs.pkgsCross.aarch64-multiplatform;
  root = ./.;
};
```

Proc-macros, build deps and build scripts build on the native host instance
(constructed automatically from the cross pkgs' buildPackages); normal and
dev deps compile for the target triple with a target linker. See
`packages.example-crate-cross` in this flake.

## Checks

- `crates.<m>.test` — compiles each test target with `rustc --test` (dev
  deps included) and runs the binaries.
- `crates.<m>.check` — `clippy-driver` over lib/bin/proc-macro targets with
  the same arg sets as `out`.
- `crates.<m>.nextest` — `cargo-nextest` offline on a synthetic workspace,
  with every registry dependency vendored from its checksum-pinned tarball
  (directory source replacement; no network, no IFD).
- `workspace.test` / `.clippy` / `.nextest` — thin aggregates.
- `nix flake check` also runs the pure-Nix unit tests and nixfmt.

## Notes and limits

- Git dependencies and custom registries are out of scope.
- Only workspace-relative path deps are supported; other path deps outside
  the flake source cannot be read at eval.
- The `nextest` variant re-runs cargo inside one derivation (it needs
  cargo's own discovery), so its caching is per-member, not per-crate.
- `cfg(...)` predicates on dependency gates are evaluated by a small
  pure-Nix matcher (`unix`, `windows`, `target_*`, any/all/not); unknown
  predicates default to excluded.

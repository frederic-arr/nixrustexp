# rustnix — implementation plan

A pure-Nix flake library that builds cargo workspaces with per-crate derivations.
Alternative to cargo2nix/crate2nix. Everything in this document is already agreed;
implement it as written.

## Requirements (final, agreed)

1. No IFD, ever. Eval reads only: flake inputs, files inside the flake source tree.
2. Cache granularity: one derivation per crate (incl. transitive deps), keyed by
   (crate, version, feature-set, target).
3. Supports cargo workspaces, including catch-all members (`members = ["crates/*"]`),
   virtual workspaces, and default-members.
4. Git deps and custom registries are explicitly out of scope for now.
5. Expected usage:
   ```nix
   let cargo = rustnix.mkWorkspace { root = ./.; ... }; in
   {
     packages.my-crate = cargo.crates.my-crate.out;
     checks.workspace = cargo.workspace.clippy;      # also .test, .nextest
     checks.mycrate  = cargo.crates.my-crate.check;  # also .test, .nextest
   }
   ```
6. Checks/tests reuse build outputs: same dep rlib/rmeta inputs, minimal rebuilds.
7. Same crate may be compiled with different feature sets (even simultaneously).
8. Custom toolchains: must work with oxalica/rust-overlay `rust-bin`, and allow
   injecting arbitrary `{ rustc, cargo, clippy }`.
9. Only workspace member crates are exposed as buildable/checkable targets;
   transitive deps are internal.
10. No-workspace (single crate) works; treat as a one-member workspace.
11. Cross-compilation works (host/target split for proc-macros + build-deps).
12. Everything is written in Nix, except one small scanner tool (Rust). Generated
    artifacts are produced by nix-packaged tooling as a human-run pre-step
    (`nix run .#rustnix-scan`), never inside an IFD.
13. Per-crate overrides: `buildInputs`, `nativeBuildInputs`, `env`, features,
    extra passthrough args.
14. Build scripts (`build.rs`) fully supported: separate compile + run + directive
    capture.
15. Source filtering, per crate and for workspace members (keep `src/`, `Cargo.toml`,
    `build.rs`, tests dirs; exclude `target/`, `.git/`, etc.).

## Core architecture (decided — do not redesign)

### Metadata acquisition: scanner, not annotation DB, not TOML-in-Nix

- `tools/scan` is a small, dependency-light Rust tool (`serde_json`, `sha2`; NO
  serde-derive needed) built by the flake via `rustPlatform.buildRustPackage` with
  its own committed `Cargo.lock`.
- The user runs `nix run .#rustnix-scan` (needs network — runs in the user env,
  outside the sandbox). The tool:
  1. Runs `cargo metadata --locked --format-version 1 [flag passthrough]` in the
     workspace root.
  2. Normalizes all absolute paths (manifest_path, target src_paths, workspace_root)
     to workspace-relative paths; non-workspace paths are left absolute and unused
     by the Nix side (registry crates are fetched by checksum, not parsed).
  3. Computes a fingerprint: tokens = schema + tool version + scan profile (the
     passthrough flags, default "default") + list of hashed files, where hashed
     files are every file named `Cargo.toml`, `Cargo.lock`, `rust-toolchain`,
     `rust-toolchain.toml` anywhere under the root, plus `.cargo/config.toml` and
     `.cargo/config` if present. Hashing: sha256 of contents. Traverse the whole
     tree EXCEPT directories named `.git`, `target`, `node_modules`. Sort the
     file list lexicographically (Nix string ordering semantics) for canonical form.
  4. Writes a deterministic, pretty-printed `rustnix.json` next to `Cargo.lock`
     (committed to the repo).
- The Nix library reads `rustnix.json` via `builtins.fromJSON (builtins.readFile ...)`
  and recomputes/compares the fingerprint on every eval (traversal over the flake
  source tree with the same skip rules and same canonical ordering). On mismatch,
  missing, or unseen/removed file: `builtins.throw` with a message telling the user
  to run `nix run .#rustnix-scan` and naming the first detected discrepancy (stale
  hash / new file / removed file / changed profile).
- Eval NEVER touches the network, never reads crate tarballs at eval time, and
  never trusts an IFD'ed result.

### rustnix.json schema v1 (prune cargo metadata to these fields)

```jsonc
{
  "schema": 1,
  "tool_version": "<crate semver of tools/scan/Cargo.toml>",
  "profile": "default",                 // or e.g. "all-features"
  "workspace_root": ".",
  "workspace_members": ["<package id>", ...],
  "workspace_default_members": ["<package id>", ...],  // absent = all members
  "packages": [
    {
      "id": "...", "name": "...", "version": "...", "source": "...",
      "checksum": "...", "edition": "2021", "links": null,
      "manifest_path": "<rel or abs>",
      "features": { "<declared feature>": ["<enables>", ...] },
      "targets": [
        { "name": "...", "kind": ["lib"|"bin"|"test"|"bench"|"example"|"proc-macro"|"custom-build"],
          "crate_types": ["..."], "src_path": "<rel or abs>", "edition": "2021" }
      ],
      "dependencies": [ /* copied verbatim from cargo metadata: name, req, source,
                          kind (absent = normal), optional, default_features,
                          features, target cfg, rename */ ]
    }
    // list sorted by "id"
  ],
  "resolve": {
    "root": "<pkg id or null>",
    "nodes": [
      { "id": "<pkg id>",
        "features": ["<resolved feature list for this node>"],
        "deps": [
          { "name": "<extern name>", "pkg": "<dep pkg id>",
            "kind": "normal"|"build"|"dev",        // absent in cargo = "normal"
            "target_cfg": "<cfg string or null>",
            "rename": "<explicit crate name or absent>" }
        ]
        // deps sorted by (name, pkg)
      }
      // nodes sorted by id
    ]
  },
  "profiles": { /* profile tables parsed from root Cargo.toml: [profile.release]
                   opt-level, lto, debug, ... incl. [profile.*.build-override] */ },
  "rustflags": [ /* resolved flags from .cargo/config.toml build.rustflags +
                    [target.*].rustflags, or [] */ ]
}
```

Determinism rules for the scanner: sort nodes by id; sort `deps` by (`name`, `pkg`);
sort packages by id; object keys in BTreeMap order (serde_json default, no
`preserve_order` feature); ignore cargo's HashMap ordering.

### Derivation model

- Each (crate, version, feature-set, target) is one derivation that invokes `rustc`
  directly — cargo is NOT invoked at build time. Deps are consumed via
  `--extern <name>=<rlib/rmeta path>` and `-L dependency=...`.
- Feature-sets that differ produce separate derivations; expose
  `crates.<name>.withFeatures [ ... ]` next to the default `crates.<name>.out`.
- Proc-macros and build-dependencies (and build scripts) compile with the HOST
  toolchain; normal and dev deps with the TARGET toolchain (cross split, req 11).
- cfg matching: implement a small matcher for common `target_cfg` strings
  (`cfg(unix)`, `cfg(windows)`, `cfg(target_os = ...)`/`target_family`/`target_arch`/
  `target_vendor`, `cfg(any(...))`, `cfg(all(...))`, `cfg(not(...))`, plain literals)
  evaluated against the target platform triple. Unknown/complex cfgs: conservatively
  include (and warn once).
- Build scripts: for each crate with a `custom-build` target, two derivations
  (script compile → script run), plus directive capture. The script run gets the
  standard cargo env vars (`OUT_DIR`, `CARGO_PKG_*`, `TARGET`, `HOST`, `NUM_JOBS`, ...)
  and its `cargo:` directive lines (`rustc-cfg`, `rustc-env`, `rustc-link-search`,
  `rustc-link-lib`, `rustc-flags`) are parsed into a machine-readable env file the
  consuming crate build reads at BUILD time (never at eval — no IFD).
- Deps with `links =` must be topologically ordered with their native libraries;
  surface `links` info for override purposes.
- Native tooling needed by build scripts (e.g. `pkg-config`, `protoc`) is provided
  via the override API, not guessed.
- Crates.io sources: `fetchurl` to
  `https://crates.io/api/v1/crates/<name>/<version>/download`, checksum-pinned
  from the lockfile data in `rustnix.json`, unpacked in the crate derivation's
  src phase.
- Profiles: map `[profile.<name>]` (`debuginfo`, `opt-level`, `lto`,
  `codegen-units`, `panic`, `incremental`, `overflow-checks`, `strip`, `rpath`,
  `debug-assertions`) to `rustc -C` flags; support `mkWorkspace { profile = "dev"|"release"; }`.

### Caching and checks

- `crates.<name>.check` (clippy), `.test` (compile+run tests), `.nextest` (run
  cargo-nextest over precompiled test binaries placed into a synthetic
  `target/<profile>/deps` of the member's package dir, `CARGO_TARGET_DIR` pointed
  there, `--offline`).
- Dev-deps and test binaries compile only in the `test`/`nextest` variants; they
  consume the SAME dep rlibs/rmeta as `out`, so only the leaf derivation differs.
- `workspace.clippy` / `workspace.test` / `workspace.nextest` are thin aggregates:
  `runCommand` depending on member check derivations (no repeated compilation).
- Only workspace members (honoring `workspace_default_members`) are exposed;
  transitive deps are internal (req 9).

### Fingerprint freshness

- `lib/fingerprint.nix` recomputes the same file set and hashes at eval and must
  match the scanner exactly (same skip dirs, same lexical order, same hashing).
- Expose `cargo.checkScanFresh` as a CI/pre-commit gate using identical logic.

## File layout (target end state)

```
flake.nix                   # lib export, packages, apps, devShells, checks, formatter
lib/
  default.nix               # public entry: mkWorkspace + toolchain + loadGraph + checkScanFresh
  graph.nix                 # rustnix.json -> normalized internal model + helpers
  fingerprint.nix           # freshness check (pure-Nix traversal + compare)
  toolchain.nix             # nixpkgs | oxalica rust-bin adapters, host/target chains
  crate.nix                 # per-crate rustc derivation (+ features, profiles, target)
  buildScript.nix           # script compile + run + directive capture
  resolver.nix              # graph walk, cfg matcher, version lookups
  checks.nix                # test/clippy/nextest per crate + workspace aggregates
  source.nix                # source filtering, per-crate include rules
tools/scan/                 # Rust scanner (Cargo.toml + Cargo.lock + src/main.rs + package.nix)
example/                    # grows in phase 11 into: virtual workspace root,
                            # members = ["crates/*"] catch-all, a proc-macro member,
                            # a build.rs example (e.g. protoc), default-members subset
tests/                      # pure-Nix unit tests (graph, fingerprint, cfg matcher)
```

## Public API

```nix
cargo = rustnix.mkWorkspace {
  pkgs = ...;                          # any pkgs incl. pkgsCross.* (req 11)
  root = ./example;                    # workspace root or crate dir (req 10)
  toolchain = {
    rustc  = ...;                      # oxalica rust-bin derivation or nixpkgs rustc;
    cargo  = ...;                      # lib/toolchain.nix provides both adapters (req 8)
    clippy = ...;                      # optional
  };
  profile = "dev" | "release";
  features.example-crate = [ "extra" ];        # req 7 (per member)
  overrides = {                                # req 13
    example-crate.env = { GEN_OUT = "1"; };    # applies to crate + its build script
    openssl-sys.nativeBuildInputs = [ pkgs.pkg-config ];
    example-crate.buildInputs = [ pkgs.protobuf ];
  };
  sourceFilter = path: type: true;             # req 15, root-level; per-crate too
};

packages.my-crate = cargo.crates.example-crate.out;
checks.workspace       = cargo.workspace.clippy;
checks.mycrate-clippy  = cargo.crates.example-crate.check;
cargo.checkScanFresh;                          # staleness gate
```

## Phases (implement in order; each must end green)

Acceptance gate: building the existing `example/` crate must keep working at all
times (`nix build` of its package output; until phase 7 provides checks, the gate
is that the crate derivation builds).

### Phase 1 — flake scaffolding
- `flake.nix`: inputs `nixpkgs` (nixos-25.05), `rust-overlay`
  (inputs.nixpkgs.follows), `systems` (github:nix-systems/default); outputs
  `lib.<system>`, `packages.rustnix-scan`, `apps.rustnix-scan`,
  `devShells.default` (toolchain + cargo-nextest), `checks.formatting`
  (nixfmt-rfc-style over the tree), `formatter`.
- `.gitignore`: `target/`, `result`, `result-*` (extend existing file).
- Gate: `nix flake check` passes; dev shell builds.

### Phase 2 — scanner (`tools/scan`)
- `tools/scan/package.nix` via `rustPlatform.buildRustPackage` + `cargoLock`.
- `tools/scan/src/main.rs`: args = workspace root (default `.`), feature/us
  passthrough flags (`--features`/`-F`/`--all-features`/`--no-default-features`),
  `--output <file>` (default `rustnix.json`); run
  `cargo metadata --locked --format-version 1`; prune to schema v1; normalize
  paths; compute fingerprint; write pretty, sorted, newline-terminated JSON.
- If cargo is not on PATH: error "run inside `nix develop`".
- Gate: running it on a copy of `example/` produces a valid `rustnix.json` with
  correct dep kinds, resolved features, and target kinds.

### Phase 3 — lib/graph.nix + lib/fingerprint.nix
- Load + validate schema/missing fields with clear errors.
- Fingerprint check + stale error naming the first discrepancy.
- Model helpers: `workspace.members`, `packageById`, `packageByNameVersion`,
  `resolvedFeatures`, `depsOf` (kinds + target cfg), `isProcMacro`,
  `buildScriptTargetsOf`, `targetsOf`, link-aware ordering.
- Gate: sample queries on the example's `rustnix.json`; eval fails cleanly when
  the file is stale.

### Phase 4 — lib/toolchain.nix
- Adapters: nixpkgs (`pkgs.rustc`/`pkgs.cargo`) and oxalica
  (`pkgs.rust-bin.<channel>.[<date>.]<profile>.override { targets; }`).
- Host/target chain awareness; cross fallback rules.

### Phase 5 — per-crate derivation (`lib/crate.nix`)
- Direct `rustc` invocation for lib/bin targets; `--extern`/`-L dependency=`;
  features → `--cfg feature="..."`; cfg matcher for target-gated deps.
- Member sources from filtered path; registry sources via checksum fetchurl.
- Gate: `nix build` of example-crate (serde + serde_derive proc-macro chain).

### Phase 6 — build scripts (`lib/build-script.nix`)
- Script compile (host) + run (host) + directive capture; OUT_DIR semantics
  identical to cargo; directives applied to consuming crate at build time.
- Gate: add a small `build.rs` to `example/` emitting `rustc-cfg` + `rustc-env`
  directives; consuming crate compiles using them.

### Phase 7 — checks (`lib/checks.nix`)
- Per-crate `test` / `clippy` / `nextest` per the caching strategy; workspace
  aggregates as thin dependents.

### Phase 8 — overrides API
- Layered: lib defaults < user overrides (req 13), applied over scanner-derived
  defaults.

### Phase 9 — cross-compilation
- `mkWorkspace { pkgs = pkgsCross.<...>; }`; host/target split for proc-macros
  and build-deps. Gate: cross-build example for `aarch64-unknown-linux-gnu`.

### Phase 10 — source filtering (`lib/source.nix`)
- Per-crate + workspace `cleanSourceWith` include rules (`Cargo.toml`,
  `build.rs`, `src/`, test dirs), excludes (`target/`, `.git/`, `node_modules/`).

### Phase 11 — example expansion + docs
- Grow `example/` into a workspace (virtual root, catch-all glob, proc-macro
  member, build.rs member, default-members subset).
- Add `tests/` for graph, fingerprint, cfg matcher.
- README: scanner workflow, `checkScanFresh`/git-hook usage, overrides, cross,
  toolchain examples.

## Conventions and hard rules for the implementer

- Nix code: nixfmt RFC style; no emoji; comments describe code behavior, not
  history.
- Eval errors must be actionable: name the file/key and the command to run.
- `rustnix.json` is a committed artifact; never regenerated inside a build.
- No IFD. No network at eval time. Registry crates fetched at BUILD time only,
  checksum-pinned from the lockfile data.
- Scanner: single binary, no serde-derive (`serde_json::Value` surgery + hand-
  built output doc), `error:`-prefixed messages, deterministic output (see
  determinism rules).
- Rust scanner deps: `serde_json`, `sha2` only (plus their closure).

## Environment notes

- Working dir: `/home/user/dev/github.com/frederic-arr/rustnix`.
- Tooling available: cargo 1.94.1, nix 2.18.2 (flakes supported).
- The repo is NOT a git repository yet (git init was approval-denied during
  planning) — init it first if your permissions allow.
- `example/` currently contains a plain single crate (`examplelib` lib +
  `examplebin` bin, deps: serde, serde_json; `Cargo.lock` present, lockfile
  format v4, 12 packages). Its `target/` dir is ignorable build cache.
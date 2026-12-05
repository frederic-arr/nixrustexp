# niru: better Nix/Rust integration

## Roadmap
- [ ] Simple crate
  - [ ] `cargo build`
  - [ ] `cargo clippy`
  - [ ] `cargo fmt`
  - [ ] `cargo test`
  - [ ] `cargo nextest`
  - [ ] `cargo bench`
- [ ] Test filtering
- [ ] Custom Rust toolchain (oxalica's)
- [ ] Features
- [ ] Multiple binaries
- [ ] Examples
- [ ] Integration tests
- [ ] Different profiles (debug, release, ...)
- [ ] External dependencies
- [ ] Transitive dependencies
- [ ] Per-dependency overrides (e.g. for built inputs)
- [ ] Cross compilation
- [ ] Workspaces

## Design
- Probably two stage? e.g. `.#niru` generates a `Cargo.nix` like crate2nix/cargo2nix BUT using `--unit-graph`
- The `Cargo.nix` can be used with things like
  - `.workspace.crates.${name}.lib`
  - `.workspace.crates.${name}.bins.${name}`
  - `.workspace.crates.${name}.examples.${name}`
  - `.workspace.crates.${name}.tests.${name}`
  - `.workspace.crates.${name}.benches.${name}`
  - Some way to run all clippy or whatever checks across the workspace
  - A simple way to expose "output" packages

# Toolchain adapters (req 8): nixpkgs (`pkgs.rustc`, `pkgs.cargo`) and
# oxalica/rust-overlay `rust-bin`, plus host/target chain construction for
# cross-compilation (req 11).
#
# A toolchain record is:
#   {
#     rustc  = drv;       # package providing <drv>/bin/rustc
#     cargo  = drv;       # package providing <drv>/bin/cargo
#     clippy = drv|null;  # optional, used by check variants
#   }
#
# The triples a toolchain builds for are not part of the record: mkWorkspace
# derives them from the pkgs it was given (stdenv hostPlatform/config), which
# already covers pkgs and pkgsCross.* and overlay stdenvs.
{ lib }:

{
  # Adapter for plain nixpkgs (also works for pkgsCross.* sets).
  fromPkgs =
    pkgs:
    if pkgs ? rustc && pkgs ? cargo then
      {
        rustc = pkgs.rustc;
        cargo = pkgs.cargo;
        clippy = pkgs.clippy or null;
      }
    else if pkgs ? buildPackages then
      throw "rustnix: pkgs does not expose rustc/cargo; pass `toolchain` explicitly or use a pkgs with rust support"
    else
      pkgs; # unreachable

  # Adapter for oxalica rust-overlay toolchains. Accepts either:
  #   - the overlay's per-component set: rust-bin.stable."1.90.0"
  #       { inherit rustc cargo clippy; }
  #   - a unified toolchain derivation from
  #       rust-bin.<channel>.[<date>.]<profile>.override { targets; }
  #     (single drv with bin/rustc, bin/cargo)
  fromRustBin =
    tool:
    if tool ? rustc && tool ? cargo then
      {
        rustc = tool.rustc;
        cargo = tool.cargo;
        clippy = tool.clippy or null;
      }
    else
      {
        rustc = tool;
        cargo = tool;
        clippy = tool;
      };
}

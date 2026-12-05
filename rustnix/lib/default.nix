# Entry: rustnix public library. Exposes mkWorkspace, toolchain adapters,
# checkScanFresh, and the low-level graph model.
{
  pkgs,
  self,
  rustOverlay,
}:

let
  lib = pkgs.lib;

  fingerprint = import ./fingerprint.nix { inherit lib; };
  graph = import ./graph.nix { inherit lib; };
  toolchain = import ./toolchain.nix { inherit lib; };
  source = import ./source.nix { inherit lib; };
  cfg = import ./cfg.nix { inherit lib; };
  crateModule = import ./crate.nix { inherit lib; };
  buildScriptModule = import ./buildScript.nix { inherit lib; };
  checksModule = import ./checks.nix { inherit lib; };

  mkWorkspace =
    (import ./mkWorkspace.nix {
      inherit lib fingerprint graph;
      crateModule = crateModule;
      buildScriptModule = buildScriptModule;
      checksModule = checksModule;
      sourceModule = source;
      cfgModule = cfg;
      toolchainModule = toolchain;
    }).mkWorkspace;
  # CI/pre-commit friendliness: eval this (throws when the committed
  # rustnix.json is stale).
  checkScanFreshFor = root: fingerprint.checkFresh root;

  # Ensure eval-time rustOverlay reference exists for consumers adding the
  # overlay; not used by the adapters directly.
  checkScanFresh = checkScanFreshFor;
in
{
  inherit
    mkWorkspace
    toolchain
    graph
    fingerprint
    checkScanFreshFor
    checkScanFresh
    ;
}

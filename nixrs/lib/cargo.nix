{ lib, pkgs }:
{ graph, lock }: let
  resolvedUnits = graph.units;
  binCrates = builtins.filter (unit: builtins.elem "bin" unit.target.kind) resolvedUnits;
  workspace = builtins.listToAttrs (map (unit: {
      name = unit.target.name;
      value = unit;
    })
    binCrates
  );
in {
  inherit workspace;
}

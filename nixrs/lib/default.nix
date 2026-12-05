{ lib, pkgs }:
{
  graph = import ./graph.nix { inherit lib pkgs; };
  cargo = import ./cargo.nix { inherit lib pkgs; };
}

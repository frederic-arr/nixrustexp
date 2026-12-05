# Pure-Nix unit tests for the rustnix library modules.
# Returns { pass, count, failures }.

{
  lib ? (import <nixpkgs> { }).lib,
}:

let
  cfg = import ../lib/cfg.nix { inherit lib; };
  fingerprint = import ../lib/fingerprint.nix { inherit lib; };
  source = import ../lib/source.nix { inherit lib; };

  t = name: cond: {
    inherit name;
    ok = if lib.isBool cond then cond else false;
  };

  pt = triple: cfg.platformFromTriple triple;
  platform = pt "x86_64-unknown-linux-gnu";
  matchesTest =
    name: expected: expr:
    t name ((cfg.matchesTarget platform expr) == expected);

  fixtureSrc = ../example;
  fixtureStr = toString fixtureSrc;
  artifact = builtins.fromJSON (builtins.readFile (fixtureSrc + "/rustnix.json"));
  recomputed = fingerprint.compute fixtureSrc artifact.profile;
  filter = source.makeFilter fixtureStr { };
  wf = source.makeFilter "/w" {
    allowedDirs = [
      [
        "crates"
        "a"
      ]
    ];
  };

  tests = [
    (t "platform x86_64-linux" (
      let
        p = pt "x86_64-unknown-linux-gnu";
      in
      p.arch == "x86_64" && p.os == "linux" && p.unix && !p.windows && p.pointerWidth == 64
    ))
    (t "platform aarch64-darwin" (
      let
        p = pt "aarch64-apple-darwin";
      in
      p.arch == "aarch64" && p.os == "darwin" && p.unix
    ))
    (t "platform windows not unix" (
      let
        p = pt "x86_64-pc-windows-msvc";
      in
      p.windows && !p.unix && p.family == "windows"
    ))
    (matchesTest "cfg(unix) on linux" true "cfg(unix)")
    (matchesTest "cfg(windows) on linux" false "cfg(windows)")
    (matchesTest "not(miri) on x86 linux" true "cfg(not(miri))")
    (matchesTest "not(unix) on linux" false "cfg(not(unix))")
    (matchesTest "any(unix, windows)" true "cfg(any(unix, windows))")
    (matchesTest "all(unix, windows)" false "cfg(all(unix, windows))")
    (matchesTest "target_os = linux" true ''cfg(target_os = "linux")'')
    (matchesTest "target_os = windows" false ''cfg(target_os = "windows")'')
    (matchesTest "target_arch x86_64" true ''cfg(target_arch = "x86_64")'')
    (matchesTest "target_pointer_width" true ''cfg(target_pointer_width = "64")'')
    (matchesTest "vendor match" true ''cfg(target_vendor = "unknown")'')
    (matchesTest "null cfg" true null)
    (matchesTest "empty cfg" true "")
    (matchesTest "bare ident excluded" false "cfg(some_custom_cfg)")
    (t "artifact freshness passes" (builtins.isAttrs (fingerprint.checkFresh fixtureSrc)))
    (t "fingerprint stable and hash-shaped" (
      recomputed.fingerprint == artifact.fingerprint && builtins.stringLength artifact.fingerprint == 64
    ))
    (t "fingerprint file list matches artifact" (recomputed.files == artifact.fingerprint_files))
    (t "filter keeps src files" (filter "${fixtureStr}/src/lib.rs" "regular"))
    (t "filter keeps build.rs" (filter "${fixtureStr}/build.rs" "regular"))
    (t "filter drops README" (!(filter "${fixtureStr}/README.md" "regular")))
    (t "filter drops target/" (!(filter "/x/target/debug" "directory")))
    (t "filter keeps manifest" (filter "${fixtureStr}/Cargo.toml" "regular"))
    (t "workspace filter keeps member files" (wf "/w/crates/a/src/lib.rs" "regular"))
    (t "prunes non-members" (!(wf "/w/crates/b/src/lib.rs" "regular")))
    # graph model smoke tests over the fixture artifact
    (graphTest "default members" (
      map (p: p.name) g.members == [
        "example-crate"
        "with-build-script"
      ]
    ))
    (graphTest "packageByName version" ((g.packageByName "with-build-script").version == "0.3.1"))
    (graphTest "deps include serde + serde_json" (
      (
        let
          ns = map (d: d.name) (g.depsOf memberEx.id);
        in
        lib.elem "serde" ns && lib.elem "serde_json" ns
      )
    ))
  ];

  graphMod = import ../lib/graph.nix { inherit lib; };
  g = graphMod.load {
    tree = fixtureSrc;
    fresh = fingerprint.checkFresh;
  };
  memberEx = lib.head (lib.filter (p: p.name == "example-crate") g.members);
  graphTest = name: cond: t "graph: ${name}" cond;

  failures = map (f: f.name) (lib.filter (x: !x.ok) tests);
in
{
  pass = failures == [ ];
  count = lib.length tests;
  inherit failures;
  inherit tests;
  debug = map (d: builtins.typeOf (d.name or d)) (g.depsOf memberEx.id);
}

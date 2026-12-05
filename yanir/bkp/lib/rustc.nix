{ lib, stdenv }:
let
  # profiles = rec {
  #   dev = {
  #     codegen = {
  #       opt-level = 0;
  #       debuginfo = 2;
  #       # split-debuginfo = '...';
  #       strip = "none";
  #       debug-assertions = true;
  #       overflow-checks = true;
  #       lto = false;
  #       panic = "unwind";
  #       incremental = true;
  #       codegen-units = 256;
  #       rpath = false;
  #     };
  #   };
  #   debug = dev // {};
  #   release = {
  #     codegen = {
  #       opt-level = 3;
  #       debuginfo = 0;
  #       # split-debuginfo = '...';
  #       strip = "none";
  #       debug-assertions = false;
  #       overflow-checks = false;
  #       lto = false;
  #       panic = "unwind";
  #       incremental = false;
  #       codegen-units = 16;
  #       rpath = false;
  #     };
  #   };
  #   test = dev // {};
  #   bench = release // {};
  # };

  rustcCodegenOpts = args@{
    code-model ? null,
    codegen-units ? null,
    collapse-macro-debuginfo ? null,
    control-flow-guard ? null,
    debug-assertions ? null,
    debuginfo ? null,
    default-linker-libraries ? null,
    dlltool ? null,
    dwarf-version ? null,
    embed-bitcode ? null,
    extra-filename ? null,
    force-frame-pointers ? null,
    force-unwind-tables ? null,
    incremental ? null,
    instrument-coverage ? null,
    jump-tables ? null,
    link-arg ? null,
    link-args ? null,
    link-dead-code ? null,
    link-self-contained ? null,
    linker ? null,
    linker-features ? null,
    linker-flavor ? null,
    linker-plugin-lto ? null,
    llvm-args ? null,
    lto ? null,
    metadata ? null,
    no-prepopulate-passes ? null,
    no-redzone ? null,
    no-vectorize-loops ? null,
    no-vectorize-slp ? null,
    opt-level ? null,
    overflow-checks ? null,
    panic ? null,
    passes ? null,
    prefer-dynamic ? null,
    profile-generate ? null,
    profile-sample-use ? null,
    profile-use ? null,
    relocation-model ? null,
    relro-level ? null,
    remark ? null,
    rpath ? null,
    save-temps ? null,
    split-debuginfo ? null,
    strip ? null,
    symbol-mangling-version ? null,
    target-cpu ? null,
    target-feature ? null,
    tune-cpu ? null,
  }: args;

  mkRustcCodegenOpts = args:
    lib.mapAttrsToList
      (name: value: "-C${name}=${toString value}")
      (lib.filterAttrs (_: value: value != null) args);

  mkRustcOptions = args@{
    cfg ? {},
    check-cfg ? {},

    # -L
    library-search-paths ? [],
    dependency-search-paths ? [],
    crate-search-paths ? [],
    native-search-paths ? [],
    framework-search-paths ? [],

    # link,

    crate-type ? [],
    crate-name,
    edition,

    # emit
    target,

    codegen ? {},

    extern ? {},
    sysroot ? null,
    remap-path-prefix ? {},
    remap-path-scope ? {},
  }: {};
in
{

}

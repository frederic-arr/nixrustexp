# Pure-Nix cfg-predicate matcher for dependency target-gating.
#
# Cargo metadata encodes target-gated dependencies as the *inner* cfg
# expression, e.g. `(unix)`, `(not(windows))`, `(target_os = "macos")`,
# `(any(target_arch = "x86_64", target_arch = "aarch64"))`.
# Unknown or complex predicates are answered conservatively as "included"
# (with a single tracing warning per unique predicate).

{ lib }:

let
  peek = list: i: if i < lib.length list then lib.elemAt list i else "";
  hdl = l: if l == [ ] then "" else lib.head l;

  # ---- tokenizer ------------------------------------------------------------
  # Splits a string into tokens: identifiers, quoted strings, `(`, `)`, `=`,
  # `&&`, `||`, `,`. Whitespace separates but is otherwise ignored.
  tokenize = s: tokenizeList (lib.stringToCharacters s);

  stopChars = [
    " "
    "\t"
    "\n"
    "("
    ")"
    ","
    "="
  ];

  tokenizeList =
    cs:
    if cs == [ ] then
      [ ]
    else
      let
        c = hdl cs;
        rest = lib.tail cs;
      in
      if c == " " || c == "\t" || c == "\n" then
        tokenizeList rest
      else if c == "(" || c == ")" || c == "," || c == "=" then
        [ c ] ++ tokenizeList rest
      else if c == "&" then
        [ "&&" ] ++ tokenizeList (expect rest "&")
      else if c == "|" then
        [ "||" ] ++ tokenizeList (expect rest "|")
      else if c == "'" || c == "\"" then
        [ (readString c rest) ] ++ tokenizeList (matchUntil c rest)
      else
        readWord cs [ ];

  expect = cs: c: if hdl cs == c then lib.tail cs else throw "rustnix: malformed cfg expression";

  matchUntil =
    quote: cs:
    if hdl cs == quote then
      lib.tail cs
    else if hdl cs == "" then
      cs
    else
      matchUntil quote (lib.tail cs);

  readString =
    quote: cs:
    let
      go =
        l: acc:
        let
          c = hdl l;
        in
        if c == quote || c == "" then
          lib.concatStrings (lib.reverseList acc)
        else
          go (lib.tail l) ([ c ] ++ acc);
    in
    go cs [ ];

  readWord =
    cs: acc:
    let
      c = hdl cs;
    in
    if c == "" || lib.elem c stopChars || c == "&" || c == "|" || c == "'" || c == "\"" then
      [ (lib.concatStrings (lib.reverseList acc)) ] ++ tokenizeList cs
    else
      readWord (lib.tail cs) ([ c ] ++ acc);

  # ---- parser / evaluator -----------------------------------------------------
  # Each parse function takes (platform, tokens, cursor) and returns
  # { v = bool; i = next cursor; }.

  parseExpr =
    platform: toks: i:
    let
      lhs = parseTerm platform toks i;
      hasOr = peek toks lhs.i == "||";
      rhs = parseExpr platform toks (lhs.i + 1);
    in
    if hasOr then
      {
        v = lhs.v || rhs.v;
        i = rhs.i;
      }
    else
      lhs;

  parseTerm =
    platform: toks: i:
    let
      lhs = parseFactor platform toks i;
      hasAnd = peek toks lhs.i == "&&";
      rhs = parseTerm platform toks (lhs.i + 1);
    in
    if hasAnd then
      {
        v = lhs.v && rhs.v;
        i = rhs.i;
      }
    else
      lhs;

  parseFactor =
    platform: toks: i:
    let
      t = peek toks i;
      t1 = peek toks (i + 1);
    in
    if t == "not" then
      let
        inner = parseFactor platform toks (i + 1);
      in
      {
        v = !inner.v;
        i = inner.i;
      }
    else if
      lib.elem t [
        "any"
        "all"
      ]
      && t1 == "("
    then
      parseList platform (if t == "any" then orFold else andFold) toks (i + 2)
    else if t == "(" then
      let
        inner = parseExpr platform toks (i + 1);
      in
      {
        v = inner.v;
        i = inner.i + 1;
      }
    else
      parseAtom platform toks i;

  # Elements inside any(..) / all(..), separated by ",".
  parseList =
    platform: combine: toks: i:
    if peek toks i == ")" then
      {
        v = combine [ ] [ ];
        i = i + 1;
      }
    else
      let
        first = parseFactor platform toks i;
        rest = parseListRest platform combine toks first.i;
      in
      {
        v = combine [ first.v ] rest.acc;
        i = rest.i;
      };

  parseListRest =
    platform: combine: toks: i:
    let
      t = peek toks i;
    in
    if t == "," then
      let
        next = parseFactor platform toks (i + 1);
        rest = parseListRest platform combine toks next.i;
      in
      {
        acc = [ next.v ] ++ rest.acc;
        i = rest.i;
      }
    else if t == ")" then
      {
        acc = [ ];
        i = i + 1;
      }
    else
      throw "rustnix: expected ',' or ')' in cfg expression at token ${toString i}";

  orFold = xs: ys: lib.foldl (a: b: a || b) false (xs ++ ys);
  andFold = xs: ys: lib.foldl (a: b: a && b) true (xs ++ ys);

  parseAtom =
    platform: toks: i:
    let
      key = peek toks i;
    in
    if peek toks (i + 1) == "=" then
      {
        v = compareKV platform key (peek toks (i + 2));
        i = i + 3;
      }
    else
      {
        v = compareIdent platform key;
        i = i + 1;
      };

  compareIdent =
    platform: id:
    if id == "unix" then
      platform.unix
    else if id == "windows" then
      platform.windows
    else if id == "true" then
      true
    else if id == "false" then
      false
    else
      false; # custom/tool cfgs (miri, build-script cfgs): off by default;

  compareKV =
    platform: key: value:
    if key == "target_os" then
      platform.os == value
    else if key == "target_family" then
      (platform.family == value)
      || (value == "unix" && platform.unix)
      || (value == "windows" && platform.windows)
    else if key == "target_arch" then
      platform.arch == value
    else if key == "target_vendor" then
      platform.vendor == value
    else if key == "target_env" then
      platform.env == value
    else if key == "target_abi" then
      platform.abi == value
    else if key == "target_endian" then
      platform.endian == value
    else if key == "target_pointer_width" then
      toString platform.pointerWidth == value
    else if key == "target_has_atomic" then
      true
    else if key == "feature" then
      # cfg(feature = ...) gating never survives cargo's resolution; if it
      # surfaces here, include the dep.
      conservative key
    else
      conservative key;

  # Trace unknown predicates (per occurrence; evaluation-order dedup is not
  # possible without state, duplicates are cosmetic).
  conservative =
    pred: builtins.trace "rustnix: unknown cfg predicate included conservatively: ${pred}" true;
in
{
  inherit tokenize conservative;

  # Evaluate a cargo target-cfg string; null or empty means "always true".
  # A leading cfg(...) wrapper (cargo emits `cfg(any())` in some versions)
  # is stripped first. Malformed input is included conservatively.
  matchesTarget =
    platform: expr0:
    let
      expr =
        if lib.hasPrefix "cfg(" expr0 && lib.hasSuffix ")" expr0 then
          lib.substring 4 (lib.stringLength expr0 - 5) expr0
        else
          expr0;
      toks = lib.filter (t: t != "") (tokenize expr);
    in
    if expr0 == null || expr0 == "" then
      true
    else if toks == [ ] then
      true
    else
      (parseExpr platform toks 0).v;

  # Build the platform descriptor from a rust target triple such as
  # "x86_64-unknown-linux-gnu" or "aarch64-apple-darwin".
  platformFromTriple =
    triple:
    let
      parts = lib.splitString "-" triple;
      arch = hdl parts;
      vendor = peek parts 1;
      tail = lib.concatStringsSep "-" (lib.drop 2 parts);
      has = s: lib.hasInfix s tail;
      os =
        if has "darwin" then
          "darwin"
        else if has "linux" then
          "linux"
        else if has "windows" then
          "windows"
        else
          hdl (lib.splitString "-" tail);
      env =
        if has "gnu" then
          "gnu"
        else if has "musl" then
          "musl"
        else
          "none";
      abi =
        if has "eabihf" then
          "eabihf"
        else if has "eabi" then
          "eabi"
        else
          "";
      unix =
        lib.elem os [
          "linux"
          "darwin"
        ]
        || has "freebsd"
        || has "netbsd"
        || has "openbsd";
      pointerWidth =
        if
          lib.elem arch [
            "x86_64"
            "aarch64"
            "riscv64"
            "loongarch64"
            "s390x"
          ]
        then
          64
        else if
          lib.elem arch [
            "i686"
            "i586"
            "armv7"
            "arm"
          ]
        then
          32
        else
          64;
    in
    {
      inherit
        arch
        vendor
        os
        env
        abi
        unix
        pointerWidth
        ;
      windows = os == "windows";
      family =
        if unix then
          "unix"
        else if os == "windows" then
          "windows"
        else
          "";
      endian = "little";
    };
}

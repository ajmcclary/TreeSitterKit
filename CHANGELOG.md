# Changelog

All notable changes to TreeSitterKit are documented here. This project adheres
to [Semantic Versioning](https://semver.org).

## 0.3.3 — 2026-11-30

### Changed

- **Platform floor lowered from macOS 27 / iOS 27 to macOS 14 / iOS 17.** The
  27 floor came from the workspace-wide Swift 6 migration, not from anything
  the bindings or the vendored grammars need. tvOS, watchOS and visionOS stay
  at 27.0. No source change and no public API change.
- **`LanguageKit` lower bound raised to `.upToNextMinor(from: "0.2.1")`.**
  0.2.1 is the first LanguageKit release with the macOS 14 / iOS 17 floor;
  SwiftPM rejects a dependency whose floor is above the consumer's, so 0.2.0
  can no longer satisfy this package. `SwiftTreeSitter` stays `exact: "0.8.0"`.

## 0.3.2 — 2026-11-13

This release remediates the 2026-11-12 full review.

### Fixed

- **TypeScript/TSX code map: constants whose value merely contains an arrow
  are globals again (regression in 0.3.1).** 0.3.1 kept arrow-function
  constants out of `variable.global` with `(#not-match? @_val "=>")`, which
  searched the whole value's text, so a top-level constant was dropped from
  the code map whenever `=>` appeared anywhere in its value: an immediately
  invoked arrow (`export const CONFIG = (() => …)()`), a call taking an arrow
  argument, an object literal with arrow members, an `as` cast or annotation
  with a function type (`forwardRef(function List…) as <T>(…) => JSX.Element`),
  or a string containing `=>`. The rule now looks at the value's node type,
  with the new `#not-kind?` predicate: a constant is left out of
  `variable.global` only when its value is itself an arrow function (plain,
  `async`, or in parentheses, comments in the parentheses allowed). Capture
  sets are those of 0.3.0 for every other value, including a parenthesized
  value with a comment (`( /* note */ call() )`, a Prettier-style commented
  JSX constant).
- **Rust, C, Java and JavaScript highlight queries: all-caps constants.**
  Rust's constant regex ended in a stray `'` (`"^[A-Z][A-Z\\d_]+$'"`, as
  upstream tree-sitter-rust has it), so since 0.3.1 no Rust identifier was
  a `constant`. In all four queries the digit class had been copied as `\d`
  rather than upstream's `\\d`; tree-sitter's string syntax drops that
  backslash, so names with digits (`HTTP2_PORT`) were never constants.

### Added

- The bundled queries can use `(#not-kind? @capture "node_type" …)`, which
  `SyntaxParser` evaluates: the match is kept only when no node of the capture
  has one of the listed types.

### Notes

- The test suite now fails on any bundled query predicate whose
  `#match?`/`#not-match?` pattern does not compile (or loses an escape, or has
  an unbalanced quote), and on any predicate name the evaluator does not
  implement (an unknown name is otherwise a silent no-op).
- Known: in the Rust highlight query the `@constructor` rule (any name
  starting with a capital) follows the `@constant` rule, as upstream's does,
  so a consumer where the last capture at a range wins colours all-caps names
  as `constructor` (typically a type colour) rather than `constant`.
- Public API is unchanged. Dependencies are unchanged: `LanguageKit`
  `.upToNextMinor(from: "0.2.0")`, `SwiftTreeSitter` `exact: "0.8.0"`.

## 0.3.1 — 2026-11-12

This release remediates the 2026-11-12 full review.

### Fixed

- **Highlight and code-map queries now evaluate their predicates.**
  `SyntaxParser.captures(in:language:)` and `codeMapCaptures(in:language:)`
  previously reported every structural match and ignored `#eq?`, `#match?`
  and the other predicates, so (for example) every Swift type name was also
  captured as `variable.builtin` and every Python identifier as `constant`.
  Captures whose predicates fail are now dropped. Consumers that styled or
  indexed by the last capture at a range will see different, correct output.
- **Consumers that pin code-map output must regenerate their expectations.**
  Evaluating predicates changes the capture sets of both the highlight and
  the code-map queries, so golden files of captures or of anything derived
  from them will differ. For example, TypeScript/TSX arrow-function `const`s
  are no longer also captured as `variable.global`, in TSX a `const`
  initialised by a call other than `forwardRef`/`memo` is no longer a
  `function.definition`,
  and Ruby `Foo.new` is no longer an `import`.

### Notes

- Public API is unchanged. Dependencies are unchanged: `LanguageKit`
  `.upToNextMinor(from: "0.2.0")`, `SwiftTreeSitter` `exact: "0.8.0"`.
- `TreeSitterDiagnostics`' ad-hoc `runQuery` still reports raw, unresolved
  matches.
- `0.3.0` (2026-07-25) has no entry of its own: it moved to Swift 6
  per-target settings, a 27.0 floor on all five platforms, and `LanguageKit`
  `.upToNextMinor(from: "0.2.0")`.

## 0.2.0

### Changed

- **Vendored all 14 standard-language grammars.** The 13 tree-sitter grammar
  SwiftPM packages that were previously revision-pinned dependencies (C, C#,
  C++, Dart, Go, Java, JavaScript, PHP, Python, Ruby, Rust, Swift, and
  TypeScript — the last providing both TypeScript and TSX) are now vendored
  directly under `Sources/Grammars/`, one C target per grammar, at the same
  exact upstream revisions. Every vendored file is byte-identical to its pinned
  upstream source (no edits, not even include paths); provenance, checksums, and
  the re-vendoring procedure are in `Sources/Grammars/VENDORED.md`. Parse,
  highlight, and code-map behavior is unchanged.
- **TreeSitterKit is now semver-consumable.** With no revision- or branch-pinned
  dependencies remaining (only `LanguageKit` and `SwiftTreeSitter@exact 0.8.0`,
  both version requirements), consumers can depend on it `from: "0.2.0"` instead
  of pinning a revision.

### Removed

- **`TreeSitterKitScannerSupport` target.** It existed only to supply the
  JavaScript and Python external scanners that clean SwiftPM resolutions of
  those grammar *packages* dropped. Each grammar's real `src/scanner.c` is now
  compiled once inside its own vendored target, so the shim and its
  `scanner-support.sha256` checksum file are gone. Each
  `tree_sitter_<lang>_external_scanner_*` symbol is defined exactly once.

### Notes

- Public API is unchanged: the same six products, the same `SyntaxParser`
  surface, and the same 14 languages via `SyntaxParser.standard()`.

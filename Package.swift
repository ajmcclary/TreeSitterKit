// swift-tools-version: 6.3
import Foundation
import PackageDescription

/// A first-party dependency. Beside a checkout of the dependency (both packages
/// checked out as git submodules of one repository, in one directory) this is
/// that checkout, so a build that also names it by path sees one location for
/// the package. Anywhere else (a clone of this repository alone, or this
/// package resolved by URL) it is the published release. Set
/// `KIT_DEPENDENCIES=url` to get the release in either case.
func firstParty(_ directory: String, _ release: Package.Dependency) -> Package.Dependency {
    let here = Context.packageDirectory
    let files = FileManager.default
    guard ProcessInfo.processInfo.environment["KIT_DEPENDENCIES"] != "url",
          files.fileExists(atPath: "\(here)/../../.gitmodules"),
          files.fileExists(atPath: "\(here)/../\(directory)/Package.swift")
    else { return release }
    return .package(path: "../\(directory)")
}

/// Swift settings applied to every Swift target and test target in this package.
///
/// The language mode is declared PER TARGET rather than package-wide (the former
/// `swiftLanguageModes: [.v6]` argument) so that each target's Swift 6 compliance
/// is independently checkable — a target cannot silently inherit the mode, and a
/// target added without these settings is visibly missing them.
///
/// The vendored tree-sitter grammar C targets are deliberately NOT given these
/// settings: a C target takes no Swift language mode.
let swiftSettings: [SwiftSetting] = [
    .swiftLanguageMode(.v6),
    .enableExperimentalFeature("StrictConcurrency")
]

/// Builds a vendored tree-sitter grammar C target.
///
/// Every vendored grammar lives at `Sources/Grammars/<name>/` with the same
/// on-disk shape: `src/parser.c` (+ `src/scanner.c` when the grammar has an
/// external scanner), the private `src/tree_sitter/*.h` headers reached via a
/// `src` header search path, and the public binding header under `include/`.
/// The preserved upstream `LICENSE` is excluded from compilation.
///
/// `disabledWarnings` silences named clang warnings that the upstream sources
/// raise, since those sources must stay byte-identical (see
/// `Sources/Grammars/VENDORED.md`). `.disableWarning` is not an unsafe flag,
/// so the package stays consumable by version; SwiftPM and Xcode already
/// suppress all warnings in a dependency resolved by URL.
func vendoredGrammar(_ name: String, scanner: Bool = true, disabledWarnings: [String] = []) -> Target {
    var sources = ["src/parser.c"]
    if scanner { sources.append("src/scanner.c") }
    return .target(
        name: name,
        path: "Sources/Grammars/\(name)",
        exclude: ["LICENSE"],
        sources: sources,
        publicHeadersPath: "include",
        cSettings: [.headerSearchPath("src")] + disabledWarnings.map { .disableWarning($0) }
    )
}

let package = Package(
    name: "TreeSitterKit",
    // Floor: macOS 14 / iOS 17. The workspace-wide Swift 6 language-mode
    // migration had raised both to 27.0 (from macOS 10.15 / iOS 13); that was
    // the workspace's default, not a technical minimum of the bindings, and a
    // consumer cannot declare a floor below a dependency's. SwiftTreeSitter
    // 0.8.0 and the vendored grammar C targets impose no floor of their own,
    // and LanguageKit 0.2.1 declares macOS 14 / iOS 17. Both are backed by a
    // build at the declared deployment target (`swift test` for macOS,
    // `xcodebuild -destination 'generic/platform=iOS'` for iOS).
    //
    // tvOS, watchOS and visionOS are RETAINED at 27.0, unchanged by the
    // macOS / iOS lowering. The string form is used for them deliberately —
    // `.tvOS(.v27)` requires swift-tools-version 6.4 and this manifest is 6.3.
    // Each was backed by a clean build rather than by inheritance from the old
    // floors:
    //
    //   xcodebuild -scheme TreeSitterKit-Package \
    //     -destination 'generic/platform=<tvOS|watchOS|visionOS>' build
    //
    // was run with all five declarations present (a build run WITHOUT the
    // declaration proves nothing — SwiftPM then supplies a default floor, so
    // the build can succeed while the declared floor stays untested). All three
    // reported BUILD SUCCEEDED against the installed tvOS 27.0 / watchOS 27.0 /
    // visionOS 27.0 SDKs.
    //
    // The binding constraint was never a UI framework: it is this package's own
    // use of `actor`, and SwiftTreeSitter 0.8.0 declares no platforms at all.
    // Nothing here is macOS-specific, which is why the non-Apple-desktop
    // platforms survive the floor raise intact.
    platforms: [
        .macOS(.v14),
        .iOS(.v17),
        .tvOS("27.0"),
        .watchOS("27.0"),
        .visionOS("27.0"),
    ],
    products: [
        .library(name: "TreeSitterCore", targets: ["TreeSitterCore"]),
        .library(name: "TreeSitterStandardLanguages", targets: ["TreeSitterStandardLanguages"]),
        .library(name: "TreeSitterGrammarAuthoring", targets: ["TreeSitterGrammarAuthoring"]),
        .library(name: "TreeSitterStandardLanguagesAuthoring", targets: ["TreeSitterStandardLanguagesAuthoring"]),
        .library(name: "TreeSitterDiagnostics", targets: ["TreeSitterDiagnostics"]),
        .library(name: "TreeSitterTestSupport", targets: ["TreeSitterTestSupport"]),
    ],
    dependencies: [
        // LanguageKit 0.2.1 is the first release with the macOS 14 / iOS 17 floor.
        // 0.2.0 declares macOS 27 / iOS 27, which SwiftPM rejects beneath this
        // package's lower floor, so the lower bound must name 0.2.1.
        firstParty(
            "LanguageKit",
            .package(url: "https://github.com/ajmcclary/LanguageKit.git", .upToNextMinor(from: "0.2.1"))
        ),
        // Pinned exactly as RepoPrompt pins it (the proven implementation this
        // package was extracted from). Upgrading to the maintained
        // tree-sitter/swift-tree-sitter upstream is a deliberate, separate change.
        // `exact:` is a version requirement — it does NOT prevent this package
        // from being consumed `from:` a semantic version.
        .package(url: "https://github.com/ChimeHQ/SwiftTreeSitter.git", exact: "0.8.0"),
        // The 14 standard grammars are VENDORED (their generated C parser and
        // scanner sources live under Sources/Grammars/, one C target per
        // grammar product) at the exact upstream revisions recorded in
        // Sources/Grammars/VENDORED.md. There are therefore NO revision- or
        // branch-pinned dependencies here, which is what makes TreeSitterKit
        // semver-consumable. Re-vendoring is a deliberate act — see
        // Sources/Grammars/VENDORED.md for the procedure.
    ],
    targets: [
        .target(
            name: "TreeSitterCore",
            dependencies: [
                .product(name: "LanguageKit", package: "LanguageKit"),
                .product(name: "SwiftTreeSitter", package: "SwiftTreeSitter"),
            ],
            swiftSettings: swiftSettings
        ),
        // Vendored grammar C targets. Each mirrors exactly what the upstream
        // grammar SwiftPM package compiled: the generated `src/parser.c` (and
        // `src/scanner.c` external scanner where the grammar has one), the
        // private `src/tree_sitter/*.h` headers, and the public Swift binding
        // header declaring `tree_sitter_<lang>()`. Sources are byte-identical
        // to the pinned upstream revisions in Sources/Grammars/VENDORED.md.
        // The JavaScript and Python scanners are now carried here (once, in
        // their real targets), which is why the old TreeSitterKitScannerSupport
        // shim is gone. `exclude: ["LICENSE"]` keeps SwiftPM from flagging the
        // preserved upstream license as an unhandled resource.
        vendoredGrammar("TreeSitterC", scanner: false),
        vendoredGrammar("TreeSitterCSharp"),
        vendoredGrammar("TreeSitterCPP"),
        vendoredGrammar("TreeSitterDart"),
        vendoredGrammar("TreeSitterGo", scanner: false),
        vendoredGrammar("TreeSitterJava", scanner: false),
        vendoredGrammar("TreeSitterJavaScript"),
        vendoredGrammar("TreeSitterPHP"),
        // Upstream scanner.c: size_t stored into 32-bit fields (serialize/deserialize).
        vendoredGrammar("TreeSitterPython", disabledWarnings: ["shorten-64-to-32"]),
        // Upstream scanner.c: unparenthesized `&&` inside `||`.
        vendoredGrammar("TreeSitterRuby", disabledWarnings: ["logical-op-parentheses"]),
        vendoredGrammar("TreeSitterRust"),
        vendoredGrammar("TreeSitterSwift"),
        // TypeScript and TSX keep their upstream nested layout because their
        // `scanner.c` includes `../../common/scanner.h` (a scanner shared by
        // both grammars). Preserving `<lang>/src/` + a sibling `common/` lets
        // that relative include resolve with no source edit.
        .target(
            name: "TreeSitterTypeScript",
            path: "Sources/Grammars/TreeSitterTypeScript",
            exclude: ["LICENSE"],
            sources: ["typescript/src/parser.c", "typescript/src/scanner.c"],
            publicHeadersPath: "include",
            cSettings: [.headerSearchPath("typescript/src")]
        ),
        .target(
            name: "TreeSitterTSX",
            path: "Sources/Grammars/TreeSitterTSX",
            exclude: ["LICENSE"],
            sources: ["tsx/src/parser.c", "tsx/src/scanner.c"],
            publicHeadersPath: "include",
            cSettings: [.headerSearchPath("tsx/src")]
        ),
        .target(
            name: "TreeSitterStandardLanguages",
            dependencies: [
                "TreeSitterCore",
                .product(name: "LanguageKit", package: "LanguageKit"),
                "TreeSitterC",
                "TreeSitterCSharp",
                "TreeSitterCPP",
                "TreeSitterDart",
                "TreeSitterGo",
                "TreeSitterJava",
                "TreeSitterJavaScript",
                "TreeSitterPHP",
                "TreeSitterPython",
                "TreeSitterRuby",
                "TreeSitterRust",
                "TreeSitterSwift",
                "TreeSitterTypeScript",
                "TreeSitterTSX",
            ],
            resources: [
                .copy("Queries")
            ],
            swiftSettings: swiftSettings
        ),
        // Ad-hoc query compilation/execution and parse-tree inspection
        // (RepoPrompt's debug tools). Kept out of TreeSitterCore's stable
        // surface; reaches Core's grammar/parse primitives via
        // `@_spi(Diagnostics)`. Imports SwiftTreeSitter, but exposes no
        // SwiftTreeSitter type publicly.
        .target(
            name: "TreeSitterDiagnostics",
            dependencies: [
                "TreeSitterCore",
                .product(name: "LanguageKit", package: "LanguageKit"),
                .product(name: "SwiftTreeSitter", package: "SwiftTreeSitter"),
            ],
            swiftSettings: swiftSettings
        ),
        // The public custom-grammar-authoring path: constructing custom-language
        // registrations (raw grammar-pointer closures). Reaches only the
        // `@_spi(GrammarAuthoring)` surface of Core, so it depends on
        // TreeSitterCore ALONE — importing this product does NOT resolve or link
        // the 14 standard grammars. The standard languages' authoring accessors
        // live in TreeSitterStandardLanguagesAuthoring.
        .target(
            name: "TreeSitterGrammarAuthoring",
            dependencies: [
                "TreeSitterCore",
                .product(name: "LanguageKit", package: "LanguageKit"),
            ],
            swiftSettings: swiftSettings
        ),
        // The public standard-languages authoring path: reading the 14 standard
        // languages' raw registrations and bundled `.scm` query sources. Links
        // TreeSitterStandardLanguages (and therefore the bundled grammars) and
        // reaches the `@_spi(GrammarAuthoring)` surface of Core and
        // StandardLanguages. Kept separate from TreeSitterGrammarAuthoring so
        // custom-grammar authors do not pull in every bundled grammar.
        .target(
            name: "TreeSitterStandardLanguagesAuthoring",
            dependencies: [
                "TreeSitterCore",
                "TreeSitterStandardLanguages",
                .product(name: "LanguageKit", package: "LanguageKit"),
            ],
            swiftSettings: swiftSettings
        ),
        .target(
            name: "TreeSitterTestSupport",
            dependencies: [
                "TreeSitterCore",
                .product(name: "LanguageKit", package: "LanguageKit"),
            ],
            swiftSettings: swiftSettings
        ),
        .testTarget(
            name: "TreeSitterKitTests",
            dependencies: [
                "TreeSitterCore",
                "TreeSitterStandardLanguages",
                "TreeSitterGrammarAuthoring",
                "TreeSitterStandardLanguagesAuthoring",
                "TreeSitterDiagnostics",
                "TreeSitterTestSupport",
            ],
            swiftSettings: swiftSettings
        ),
    ]
    // No package-level `swiftLanguageModes:` — the Swift 6 language mode is
    // declared per target via `swiftSettings` (see `swiftSettings` above).
)

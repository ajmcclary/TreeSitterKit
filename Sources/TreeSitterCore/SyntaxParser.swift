import Foundation
import LanguageKit
import SwiftTreeSitter
import tree_sitter // for TSLanguage

/// An editor-neutral tree-sitter parsing engine.
///
/// `SyntaxParser` is the extraction of RepoPrompt's proven `SyntaxManager`:
/// it owns grammar wrappers and compiled queries, guards input size, and runs
/// highlight and code-map queries, returning only package-owned `Sendable`
/// value types (``SyntaxCapture``, ``SyntaxTreeSummary``). No SwiftTreeSitter
/// or grammar type appears in any public signature.
///
/// Ad-hoc query compilation/execution and parse-tree inspection are not part of
/// this stable surface; import the `TreeSitterDiagnostics` product for those.
///
/// ## Serialization policy
///
/// Tree-sitter language wrappers, parsers, compiled queries, and especially
/// query cursors own C state; cursors are stateful and must never be shared
/// across threads. RepoPrompt serialized every tree-sitter entry point behind
/// a single recursive lock. Here the actor **is** that gate: all parsing and
/// query execution is actor-isolated, so operations run one at a time, and
/// every query cursor is created, consumed, and discarded within a single
/// isolated call. Concurrent callers are therefore safe and produce results
/// identical to serial execution.
///
/// ## Input-size policy
///
/// Content over ``SyntaxInputLimits`` thresholds is refused before any
/// tree-sitter work: ``captures(in:language:)`` and
/// ``codeMapCaptures(in:language:)`` return `[]`,
/// ``parseSummary(of:language:)`` returns `nil` (matching RepoPrompt's
/// behavior). Use ``oversizeReason(for:)`` to learn why content was refused.
///
/// An empty result alone does not say why it is empty: the content may be over
/// a limit, or may simply contain nothing the query captures. Highlighting has
/// an additional limit, ``SyntaxInputLimits/highlightMaxLineCount``, that
/// ``oversizeReason(for:)`` does not report.
///
/// ## Lifetime
///
/// Reuse one parser rather than creating one per file: it keeps grammar
/// wrappers and compiled queries for as long as it lives. It keeps no source
/// text or syntax trees, so each call parses its whole input again and the
/// results remain valid after the parser is gone. Calls do not check for task
/// cancellation; check it before calling if a newer edit has made the work
/// obsolete.
public actor SyntaxParser {
    /// The input-size thresholds this parser enforces, fixed at creation. To use
    /// other limits, create another parser.
    public nonisolated let limits: SyntaxInputLimits

    private nonisolated let registrationsByLanguage: [LanguageID: SyntaxLanguageRegistration]

    // Grammar wrappers are created lazily and cached (RepoPrompt pre-warmed
    // at startup; laziness is behaviorally equivalent and avoids paying for
    // unused grammars).
    private var languageCache: [LanguageID: Language] = [:]

    // Compiled queries are cached per language, including failures, so a
    // broken query is compiled (and reported) once (RepoPrompt cached
    // highlight results the same way; its code-map store cached via static
    // initialization).
    private var highlightQueryCache: [LanguageID: Result<Query, SyntaxParserError>] = [:]
    private var codeMapQueryCache: [LanguageID: Result<Query, SyntaxParserError>] = [:]

    /// Creates a parser from language registrations.
    ///
    /// - Parameters:
    ///   - registrations: One registration per language. If multiple
    ///     registrations name the same language, the last one wins.
    ///   - limits: Input-size thresholds; defaults to RepoPrompt's shipping
    ///     values (``SyntaxInputLimits/standard``).
    public init(registrations: [SyntaxLanguageRegistration], limits: SyntaxInputLimits = .standard) {
        self.registrationsByLanguage = Dictionary(
            registrations.map { ($0.language, $0) },
            uniquingKeysWith: { _, last in last }
        )
        self.limits = limits
    }

    // MARK: - Language support (nonisolated, immutable after init)

    /// Every language this parser has a registration for.
    public nonisolated var supportedLanguages: Set<LanguageID> {
        Set(registrationsByLanguage.keys)
    }

    /// Whether the language has a registration in this parser.
    public nonisolated func isSupported(_ language: LanguageID) -> Bool {
        registrationsByLanguage[language] != nil
    }

    /// Whether the language is registered with a highlight query.
    public nonisolated func supportsHighlighting(_ language: LanguageID) -> Bool {
        registrationsByLanguage[language]?.highlightQuerySource != nil
    }

    /// Whether the language is registered with a code-map query. This is
    /// stricter than ``isSupported(_:)``, mirroring RepoPrompt's
    /// `supportsCodeMap(fileExtension:)`.
    public nonisolated func supportsCodeMap(_ language: LanguageID) -> Bool {
        registrationsByLanguage[language]?.codeMapQuerySource != nil
    }

    /// Whether consumers should use lightweight (raw declaration text)
    /// code-map extraction for this language (RepoPrompt's
    /// `isLightweight(language:)`).
    public nonisolated func usesLightweightCodeMapExtraction(_ language: LanguageID) -> Bool {
        registrationsByLanguage[language]?.usesLightweightCodeMapExtraction ?? false
    }

    /// Resolves a file extension to a **supported** language.
    ///
    /// Identity detection is LanguageKit's ``LanguageCatalog`` (case- and
    /// dot-insensitive); the result is non-`nil` only when the detected
    /// language is registered in this parser.
    public nonisolated func supportedLanguage(forFileExtension fileExtension: String) -> LanguageID? {
        guard let id = LanguageCatalog.language(forExtension: fileExtension)?.id else { return nil }
        return isSupported(id) ? id : nil
    }

    /// Returns a reason if the provided content should skip tree-sitter
    /// parsing, or `nil` when it is within the general parse limits.
    ///
    /// This measures the content on the caller's thread, without waiting for
    /// the actor. It does not consider
    /// ``SyntaxInputLimits/highlightMaxLineCount``, so ``captures(in:language:)``
    /// can return `[]` for size even when this returns `nil`.
    public nonisolated func oversizeReason(for content: String) -> SyntaxOversizeReason? {
        limits.oversizeReason(for: content)
    }

    // MARK: - Parsing

    /// Parses content and returns a value-only summary.
    ///
    /// A summary is not a syntax check: content with syntax errors normally
    /// still produces a root node.
    ///
    /// - Returns: The summary, or `nil` when the content is oversized, the
    ///   grammar is unavailable, or parsing produced no root node (matching
    ///   RepoPrompt's `parseSummary`).
    /// - Throws: ``SyntaxParserError/unsupportedLanguage(_:)`` when the
    ///   language has no registration.
    public func parseSummary(of content: String, language: LanguageID) throws -> SyntaxTreeSummary? {
        let registration = try registration(for: language)
        if limits.oversizeReason(for: content) != nil {
            return nil
        }
        guard let grammar = try? grammarLanguage(for: registration) else { return nil }
        guard let tree = try parseTree(content: content, grammar: grammar),
              let root = tree.rootNode else {
            return nil
        }
        return SyntaxTreeSummary(
            language: language,
            rootNodeType: root.nodeType,
            hasRootNode: true
        )
    }

    /// Whether parsing the content produces a root node.
    ///
    /// Do not use this to validate source code: it normally returns `true` for
    /// content with syntax errors, and it returns `false` for oversized content.
    ///
    /// - Throws: The same errors as ``parseSummary(of:language:)``.
    public func parseSucceeds(_ content: String, language: LanguageID) throws -> Bool {
        try parseSummary(of: content, language: language)?.hasRootNode == true
    }

    // MARK: - Captures

    /// Runs the language's highlight query and returns its captures.
    ///
    /// Ranges are UTF-16 offsets into `content`; see ``SyntaxCapture``. Captures
    /// can overlap, and one range can carry several names, so decide how your
    /// theme combines them.
    ///
    /// Behavior (matching RepoPrompt's `highlight`):
    /// - Content over ``SyntaxInputLimits/highlightMaxLineCount`` lines, or
    ///   over the general parse limits, returns `[]`.
    /// - A language registered without a highlight query, or whose grammar is
    ///   unavailable, returns `[]`.
    /// - A highlight query that fails to compile throws, unless the
    ///   registration tolerates highlight failure, in which case `[]` is
    ///   returned. The compilation result (success or failure) is cached.
    ///
    /// - Throws: ``SyntaxParserError/unsupportedLanguage(_:)`` when the
    ///   language has no registration;
    ///   ``SyntaxParserError/queryCompilationFailed(language:kind:details:)``
    ///   on a non-tolerated compile failure.
    public func captures(in content: String, language: LanguageID) throws -> [SyntaxCapture] {
        let registration = try registration(for: language)

        // Fast, zero-allocation line guard (bails early once past the limit).
        guard SyntaxInputLimits.exceededLineCount(in: content.utf8, limit: limits.highlightMaxLineCount) == nil else {
            return []
        }
        if limits.oversizeReason(for: content) != nil {
            return []
        }

        guard let grammar = try? grammarLanguage(for: registration) else { return [] }

        let query: Query
        switch highlightQuery(for: registration, grammar: grammar) {
        case nil:
            return []
        case .success(let compiled)?:
            query = compiled
        case .failure(let error)?:
            if registration.toleratesHighlightQueryFailure {
                return []
            }
            throw error
        }

        guard let tree = try parseTree(content: content, grammar: grammar),
              let root = tree.rootNode else {
            return []
        }

        // Cursors are stateful: create per operation, consume within this
        // isolated call, never shared.
        return Self.resolvedCaptures(query: query, root: root, tree: tree, content: content)
    }

    /// Runs the language's code-map query and returns its captures.
    ///
    /// Ranges are UTF-16 offsets into `content`; see ``SyntaxCapture``.
    ///
    /// Behavior (matching RepoPrompt's `codeMap`): oversized content returns
    /// `[]`, as does an unavailable grammar; otherwise a missing or
    /// non-compiling code-map query throws. Because size is checked first, use
    /// ``supportsCodeMap(_:)`` rather than a successful call to detect support.
    /// ``SyntaxInputLimits/highlightMaxLineCount`` does not apply.
    ///
    /// - Throws: ``SyntaxParserError/unsupportedLanguage(_:)``,
    ///   ``SyntaxParserError/missingQuery(_:_:)``, or
    ///   ``SyntaxParserError/queryCompilationFailed(language:kind:details:)``.
    public func codeMapCaptures(in content: String, language: LanguageID) throws -> [SyntaxCapture] {
        let registration = try registration(for: language)
        if limits.oversizeReason(for: content) != nil {
            return []
        }
        guard let grammar = try? grammarLanguage(for: registration) else { return [] }

        let query = try codeMapQuery(for: registration, grammar: grammar)

        guard let tree = try parseTree(content: content, grammar: grammar),
              let root = tree.rootNode else {
            return []
        }

        return Self.resolvedCaptures(query: query, root: root, tree: tree, content: content)
    }

    // MARK: - Internals

    /// Executes `query` and returns the captures of the matches whose
    /// predicates (`#eq?`, `#match?`, `#any-of?`, …) hold for `content`.
    ///
    /// `QueryCursor` yields every structural match; predicates are evaluated
    /// only by `resolve(with:)`, so skipping it reports captures such as
    /// `(#eq? @variable.builtin "Self")` for every type name.
    ///
    /// The bundled queries may also use `(#not-kind? @capture "type" …)`,
    /// which TreeSitterKit evaluates itself (SwiftTreeSitter passes unknown
    /// predicates through): the match is kept only when no node of
    /// `@capture` has one of the listed node types. It lets a query exclude
    /// a node by its syntax-tree type, which a query pattern cannot negate
    /// and a text predicate can only approximate.
    private static func resolvedCaptures(query: Query, root: Node, tree: MutableTree, content: String) -> [SyntaxCapture] {
        let cursor = query.execute(node: root, in: tree)
        return cursor
            .resolve(with: Predicate.Context(string: content))
            .filter(satisfiesNodeKindPredicates)
            .highlights()
            .map { SyntaxCapture(name: $0.name, range: $0.range) }
    }

    /// Name of the node-type predicate evaluated by ``resolvedCaptures``.
    static let notKindPredicateName = "not-kind?"

    private static func satisfiesNodeKindPredicates(_ match: QueryMatch) -> Bool {
        for predicate in match.predicates {
            guard case let .generic(name, strings, captureNames) = predicate,
                  name == notKindPredicateName else { continue }
            let excluded = Set(strings)
            for captureName in captureNames {
                for capture in match.captures(named: captureName)
                where capture.node.nodeType.map(excluded.contains) == true {
                    return false
                }
            }
        }
        return true
    }

    /// Resolves the registration for a language, throwing when unsupported.
    ///
    /// Exposed to the `TreeSitterDiagnostics` module (same package) via
    /// `@_spi(Diagnostics)` so the ad-hoc-query / tree-inspection API can live
    /// in its own product without duplicating this lookup. Not part of the
    /// stable public surface.
    @_spi(Diagnostics)
    public nonisolated func registration(for language: LanguageID) throws -> SyntaxLanguageRegistration {
        guard let registration = registrationsByLanguage[language] else {
            throw SyntaxParserError.unsupportedLanguage(language)
        }
        return registration
    }

    /// Lazily builds and caches the grammar wrapper for a registration.
    ///
    /// Exposed to `TreeSitterDiagnostics` via `@_spi(Diagnostics)`. The return
    /// type is a SwiftTreeSitter value; it appears only in this within-package
    /// SPI signature, never in the stable public API.
    @_spi(Diagnostics)
    public func grammarLanguage(for registration: SyntaxLanguageRegistration) throws -> Language {
        if let cached = languageCache[registration.language] {
            return cached
        }
        guard let raw = registration.grammar() else {
            throw SyntaxParserError.grammarUnavailable(registration.language)
        }
        let language = Language(language: raw.assumingMemoryBound(to: TSLanguage.self))
        languageCache[registration.language] = language
        return language
    }

    /// Parses content against a grammar wrapper.
    ///
    /// Exposed to `TreeSitterDiagnostics` via `@_spi(Diagnostics)`; the
    /// SwiftTreeSitter parameter/return types appear only in this within-package
    /// SPI signature.
    @_spi(Diagnostics)
    public func parseTree(content: String, grammar: Language) throws -> MutableTree? {
        let parser = Parser()
        try parser.setLanguage(grammar)
        return parser.parse(content)
    }

    /// Cached highlight-query lookup. `nil` when the registration has no
    /// highlight query source.
    private func highlightQuery(
        for registration: SyntaxLanguageRegistration,
        grammar: Language
    ) -> Result<Query, SyntaxParserError>? {
        if let cached = highlightQueryCache[registration.language] {
            return cached
        }
        guard let source = registration.highlightQuerySource else { return nil }
        let result: Result<Query, SyntaxParserError>
        do {
            result = .success(try Query(language: grammar, data: Data(source.utf8)))
        } catch {
            result = .failure(SyntaxParserError.queryCompilationFailed(
                language: registration.language,
                kind: .highlights,
                details: String(describing: error)
            ))
        }
        highlightQueryCache[registration.language] = result
        return result
    }

    /// Cached code-map-query lookup; throws when missing or non-compiling.
    private func codeMapQuery(
        for registration: SyntaxLanguageRegistration,
        grammar: Language
    ) throws -> Query {
        if let cached = codeMapQueryCache[registration.language] {
            return try cached.get()
        }
        guard let source = registration.codeMapQuerySource else {
            throw SyntaxParserError.missingQuery(registration.language, .codeMap)
        }
        let result: Result<Query, SyntaxParserError>
        do {
            result = .success(try Query(language: grammar, data: Data(source.utf8)))
        } catch {
            result = .failure(SyntaxParserError.queryCompilationFailed(
                language: registration.language,
                kind: .codeMap,
                details: String(describing: error)
            ))
        }
        codeMapQueryCache[registration.language] = result
        return try result.get()
    }

    private static func textPreview(for range: NSRange, in content: String) -> String {
        guard let stringRange = Range(range, in: content) else { return "" }
        let raw = String(content[stringRange])
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\t", with: "\\t")
        if raw.count <= 80 { return raw }
        return String(raw.prefix(80)) + "…"
    }
}

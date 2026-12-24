import Foundation
import LanguageKit

/// The kind of query a ``SyntaxParser`` runs.
public enum SyntaxQueryKind: String, Hashable, Sendable, CaseIterable {
    /// Highlighting query (RepoPrompt's "optimized" highlight queries).
    case highlights
    /// Code-map / structure-extraction query.
    case codeMap
    /// An ad-hoc query supplied by the caller (see
    /// ``SyntaxParser/runQuery(_:on:language:)`` and
    /// ``SyntaxParser/compileQuery(_:language:)``).
    case adHoc
}

/// Typed errors thrown by ``SyntaxParser``.
///
/// Oversized content is not an error; see ``SyntaxInputLimits``. Keep a general
/// `catch` as well: ``SyntaxParser`` methods use untyped `throws`, and an error
/// from the underlying tree-sitter binding (for example, when it rejects a
/// custom grammar) is passed through unchanged.
public enum SyntaxParserError: Error, Hashable, Sendable {
    /// The language has no registration in this parser. Thrown before the
    /// content's size is checked.
    case unsupportedLanguage(LanguageID)

    /// The language is registered but its grammar function returned no
    /// language pointer.
    ///
    /// Thrown by the `TreeSitterDiagnostics` methods. The capture and summary
    /// methods in `TreeSitterCore` return an empty result or `nil` instead.
    case grammarUnavailable(LanguageID)

    /// The language is registered but carries no query of the requested kind.
    ///
    /// Thrown for code-map queries only. A missing highlight query produces no
    /// captures; check ``SyntaxParser/supportsHighlighting(_:)`` to tell that
    /// apart from content with nothing to highlight.
    case missingQuery(LanguageID, SyntaxQueryKind)

    /// A query failed to compile against the language's grammar.
    ///
    /// `details` is diagnostic text for the query's author; do not parse it.
    case queryCompilationFailed(language: LanguageID, kind: SyntaxQueryKind, details: String)

    /// Parsing produced no tree or no root node.
    ///
    /// Thrown by the `TreeSitterDiagnostics` methods. This does not report
    /// syntax errors in the content: tree-sitter recovers from those and still
    /// produces a tree.
    case parseFailed(LanguageID)
}

extension SyntaxParserError: LocalizedError {
    /// An English description, also available as `localizedDescription`.
    public var errorDescription: String? {
        switch self {
        case .unsupportedLanguage(let language):
            return "Unsupported language: \(language.rawValue)"
        case .grammarUnavailable(let language):
            return "No tree-sitter grammar pointer available for language: \(language.rawValue)"
        case .missingQuery(let language, let kind):
            return "Missing \(kind.rawValue) query for language: \(language.rawValue)"
        case .queryCompilationFailed(let language, let kind, let details):
            return "Failed to compile \(kind.rawValue) query for \(language.rawValue): \(details)"
        case .parseFailed(let language):
            return "Parse produced no root node for language: \(language.rawValue)"
        }
    }
}

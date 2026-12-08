import Foundation

/// The plugin's user-facing strings.
///
/// They live in `Localizable.strings` of the plugin's own bundle
/// (`IsiX/Sources/Resources/<language>.lproj`), in English and Brazilian Portuguese. The key is
/// the English text, so a key with no string reads as English: that is what the legacy build,
/// which has no strings, and the command-line tests show. The bundle is the one that holds this
/// code, not the application's, and the system picks the language the application runs in when
/// the plugin has it.
///
/// What goes to the model stays in English whatever the user's language: the system prompt, the
/// tool definitions and results. A text that both reach, such as a tool error, has an English
/// rendering for the model (`english`) and a translated one for the user (`format`).
enum L10n {
    /// The bundle the strings are read from.
    static let bundle = Bundle(for: BundleToken.self)

    /// The string for `key`.
    static func string(_ key: String) -> String {
        bundle.localizedString(forKey: key, value: key, table: nil)
    }

    /// The string for `key`, a format whose `%@` and `%ld` placeholders take `arguments`.
    static func format(_ key: String, _ arguments: CVarArg...) -> String {
        format(key, arguments: arguments)
    }

    static func format(_ key: String, arguments: [CVarArg]) -> String {
        arguments.isEmpty ? string(key) : String(format: string(key), locale: Locale.current, arguments: arguments)
    }

    /// The English text of `key` with `arguments`, as the model reads it.
    static func english(_ key: String, _ arguments: CVarArg...) -> String {
        english(key, arguments: arguments)
    }

    static func english(_ key: String, arguments: [CVarArg]) -> String {
        arguments.isEmpty ? key : String(format: key, locale: Locale(identifier: "en_US_POSIX"), arguments: arguments)
    }

    /// What the model reads of an error: the English text of the plugin's own errors, the
    /// description of any other.
    static func modelText(of error: Error) -> String {
        if let error = error as? ToolError { return error.message }
        if let error = error as? QueryError { return error.englishDescription }
        return error.localizedDescription
    }
}

private final class BundleToken {}

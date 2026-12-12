import Foundation
import Observation

/// App language (Settings → Language). Views re-render instantly when it changes,
/// because every `L(...)` reads `code` through Observation.
@Observable
final class AppLanguage {
    static let shared = AppLanguage()

    /// "" = same as the device, "en", "ru".
    var code: String = UserDefaults.standard.string(forKey: "appLanguage") ?? "" {
        didSet { UserDefaults.standard.set(code, forKey: "appLanguage") }
    }

    var isRussian: Bool {
        code == "ru" || (code.isEmpty && Locale.preferredLanguages.first?.hasPrefix("ru") == true)
    }

    /// For dates and times.
    var locale: Locale {
        if isRussian { return Locale(identifier: "ru_RU") }
        return code == "en" ? Locale(identifier: "en_US") : .current
    }
}

/// Translates an English UI string. Unknown strings stay English.
func L(_ english: String) -> String {
    AppLanguage.shared.isRussian ? (Russian.strings[english] ?? english) : english
}

/// Translates a template, then fills each "%@" in order: LF("Reply to %@", name).
func LF(_ english: String, _ args: Any...) -> String {
    var result = L(english)
    for arg in args {
        guard let range = result.range(of: "%@") else { break }
        result.replaceSubrange(range, with: "\(arg)")
    }
    return result
}

/// "3 meetings" / "3 встречи". Russian has three plural forms.
func countText(_ n: Int, _ en: (one: String, many: String), _ ru: (one: String, few: String, many: String)) -> String {
    guard AppLanguage.shared.isRussian else { return "\(n) \(n == 1 ? en.one : en.many)" }
    let m10 = n % 10, m100 = n % 100
    let word = m10 == 1 && m100 != 11 ? ru.one : (2...4).contains(m10) && !(12...14).contains(m100) ? ru.few : ru.many
    return "\(n) \(word)"
}

extension Date {
    /// Like `formatted(date:time:)`, in the app's language.
    func text(date: FormatStyle.DateStyle = .omitted, time: FormatStyle.TimeStyle = .omitted) -> String {
        formatted(FormatStyle(date: date, time: time, locale: AppLanguage.shared.locale))
    }
}

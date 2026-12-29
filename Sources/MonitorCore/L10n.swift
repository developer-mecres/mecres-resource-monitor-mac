import Foundation

// Translations of every user-facing string, in 50 languages.
//
// - Source strings are the English text (gettext style), as in L with "Memory".
// - Each language is one JSON file, i18n/<tag>.json at the repo root, copied
//   by scripts/make-app.sh into Contents/Resources/i18n. The same files and
//   format as the Windows app.
// - Placeholders are positional: {0}, {1}. A literal brace is {{ or }}.
// - Plurals use the CLDR categories for whole numbers:
//   LN with "{0} alert", "{0} alerts" and n.
// - The same English word with two meanings gets a context:
//   LC with "memory\u{4}Free" (context, U+0004, the word).
// - Missing keys fall back to English.
//
// The language is the one macOS picked for this app (System Settings >
// General > Language & Region > Applications, or the system language), from
// the .lproj folders the app ships. It is read once, on first use; the
// catalog is immutable after that, so lookups from any thread are safe.

public struct L10nLanguage: Sendable, Equatable {
    public let tag: String
    public let native: String
    public let rtl: Bool
}

public enum L10nPlural: String, Sendable, CaseIterable {
    case zero, one, two, few, many, other
}

public enum L10n {
    private static let names: [(String, String)] = [
        ("en", "English"), ("es", "Español (España)"), ("es-419", "Español (Latinoamérica)"),
        ("pt-BR", "Português (Brasil)"), ("pt-PT", "Português (Portugal)"), ("fr", "Français"),
        ("de", "Deutsch"), ("it", "Italiano"), ("nl", "Nederlands"), ("pl", "Polski"),
        ("uk", "Українська"), ("ru", "Русский"), ("ro", "Română"), ("el", "Ελληνικά"),
        ("cs", "Čeština"), ("hu", "Magyar"), ("sv", "Svenska"), ("da", "Dansk"),
        ("nb", "Norsk bokmål"), ("fi", "Suomi"), ("sk", "Slovenčina"), ("bg", "Български"),
        ("sr-Latn", "Srpski (latinica)"), ("hr", "Hrvatski"), ("tr", "Türkçe"),
        ("ar", "العربية"), ("he", "עברית"), ("fa", "فارسی"), ("ur", "اردو"),
        ("hi", "हिन्दी"), ("bn", "বাংলা"), ("pa", "ਪੰਜਾਬੀ"), ("mr", "मराठी"),
        ("gu", "ગુજરાતી"), ("ta", "தமிழ்"), ("te", "తెలుగు"), ("kn", "ಕನ್ನಡ"),
        ("ml", "മലയാളം"), ("or", "ଓଡ଼ିଆ"), ("id", "Bahasa Indonesia"), ("ms", "Bahasa Melayu"),
        ("vi", "Tiếng Việt"), ("th", "ไทย"), ("fil", "Filipino"), ("ja", "日本語"),
        ("ko", "한국어"), ("zh-Hans", "简体中文"), ("zh-Hant", "繁體中文"), ("sw", "Kiswahili"),
        ("am", "አማርኛ"),
    ]

    public static let languages: [L10nLanguage] = names.map { pair in
        L10nLanguage(tag: pair.0, native: pair.1, rtl: ["ar", "he", "fa", "ur"].contains(pair.0))
    }

    /// The catalog for this run.
    public static let shared: L10nCatalog = {
        let tag = choose(Bundle.main.preferredLocalizations + Locale.preferredLanguages).tag
        return L10nCatalog.bundled(tag: tag)
    }()

    public static var isRTL: Bool { shared.language.rtl }

    /// The best supported language for the user's preferred languages.
    public static func choose(_ preferred: [String]) -> L10nLanguage {
        for p in preferred {
            if let l = matchOne(p) { return l }
        }
        return languages[0]
    }

    static func find(_ tag: String) -> L10nLanguage? {
        languages.first { $0.tag.lowercased() == tag.lowercased() }
    }

    static func matchOne(_ raw: String) -> L10nLanguage? {
        let cleaned = raw.split(whereSeparator: { $0 == "." || $0 == "@" }).first.map(String.init) ?? ""
        let parts = cleaned.replacingOccurrences(of: "_", with: "-").split(separator: "-").map { $0.lowercased() }
        guard let lang = parts.first else { return nil }
        let rest = Array(parts.dropFirst())
        let tag: String
        switch lang {
        case "zh":
            tag = rest.contains(where: { ["hant", "tw", "hk", "mo"].contains($0) }) ? "zh-Hant" : "zh-Hans"
        case "es":
            tag = (rest.isEmpty || rest.contains("es")) ? "es" : "es-419"
        case "pt":
            tag = rest.contains(where: { ["pt", "ao", "mz"].contains($0) }) ? "pt-PT" : "pt-BR"
        case "no", "nb", "nn": tag = "nb"
        case "tl", "fil": tag = "fil"
        case "sr", "sh", "bs": tag = "sr-Latn"
        case "iw": tag = "he"
        case "in": tag = "id"
        default: tag = lang
        }
        return find(tag)
    }

    /// CLDR cardinal plural category for the whole number n.
    public static func pluralCategory(_ tag: String, _ n: Int) -> L10nPlural {
        let n = abs(n)
        let m10 = n % 10, m100 = n % 100
        let slavicFew = (2...4).contains(m10) && !(12...14).contains(m100)
        let base = tag.split(separator: "-").first.map(String.init) ?? tag
        switch base {
        case "ja", "ko", "zh", "th", "vi", "id", "ms":
            return .other
        case "fr", "hi", "bn", "gu", "kn", "fa", "am", "pa":
            return n <= 1 ? .one : .other
        case "pt" where tag != "pt-PT":
            return n <= 1 ? .one : .other
        case "ru", "uk":
            if m10 == 1 && m100 != 11 { return .one }
            return slavicFew ? .few : .many
        case "pl":
            if n == 1 { return .one }
            return slavicFew ? .few : .many
        case "cs", "sk":
            if n == 1 { return .one }
            return (2...4).contains(n) ? .few : .other
        case "hr", "sr":
            if m10 == 1 && m100 != 11 { return .one }
            return slavicFew ? .few : .other
        case "ro":
            if n == 1 { return .one }
            // CLDR: n = 0, or n % 100 = 1..19 (101 and 1001 too; 1 is "one").
            return (n == 0 || (1...19).contains(m100)) ? .few : .other
        case "ar":
            switch n {
            case 0: return .zero
            case 1: return .one
            case 2: return .two
            default:
                if (3...10).contains(m100) { return .few }
                if (11...99).contains(m100) { return .many }
                return .other
            }
        case "he":
            return n == 1 ? .one : (n == 2 ? .two : .other)
        case "fil":
            return (n <= 3 || ![4, 6, 9].contains(m10)) ? .one : .other
        default:
            return n == 1 ? .one : .other
        }
    }

    public static func requiredCategories(_ tag: String) -> Set<L10nPlural> {
        let base = tag.split(separator: "-").first.map(String.init) ?? tag
        switch base {
        case "ja", "ko", "zh", "th", "vi", "id", "ms": return [.other]
        case "ru", "uk", "pl": return [.one, .few, .many]
        case "cs", "sk", "hr", "sr", "ro": return [.one, .few, .other]
        case "ar": return [.zero, .one, .two, .few, .many, .other]
        case "he": return [.one, .two, .other]
        default: return [.one, .other]
        }
    }

    public static func decimalSeparator(_ tag: String) -> Character {
        let comma: Set<String> = ["es", "pt-BR", "pt-PT", "fr", "de", "it", "nl", "pl", "uk", "ru", "ro", "el",
                                  "cs", "hu", "sv", "da", "nb", "fi", "sk", "bg", "sr-Latn", "hr", "tr", "id", "vi"]
        return comma.contains(tag) ? "," : "."
    }

    /// Puts args into {0}, {1} ...; {{ and }} are literal braces. An index
    /// with no argument stays as written.
    public static func fill(_ pattern: String, _ args: [Any]) -> String {
        var out = ""
        let chars = Array(pattern)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if c == "{", i + 1 < chars.count, chars[i + 1] == "{" { out.append("{"); i += 2; continue }
            if c == "}", i + 1 < chars.count, chars[i + 1] == "}" { out.append("}"); i += 2; continue }
            if c == "{" {
                var j = i + 1
                var digits = ""
                while j < chars.count, chars[j].isASCII, chars[j].isNumber { digits.append(chars[j]); j += 1 }
                if !digits.isEmpty, j < chars.count, chars[j] == "}", let n = Int(digits), n < args.count {
                    out += String(describing: args[n])
                    i = j + 1
                    continue
                }
            }
            out.append(c)
            i += 1
        }
        return out
    }

    /// The placeholders a pattern uses, sorted (for the catalog tests).
    public static func placeholders(_ pattern: String) -> [Int] {
        let s = pattern.replacingOccurrences(of: "{{", with: "").replacingOccurrences(of: "}}", with: "")
        var found = Set<Int>()
        let chars = Array(s)
        var i = 0
        while i < chars.count {
            if chars[i] == "{" {
                var j = i + 1
                var digits = ""
                while j < chars.count, chars[j].isASCII, chars[j].isNumber { digits.append(chars[j]); j += 1 }
                if !digits.isEmpty, j < chars.count, chars[j] == "}", let n = Int(digits) { found.insert(n) }
                i = j
            } else {
                i += 1
            }
        }
        return found.sorted()
    }

    static func stripContext(_ key: String) -> String {
        if let r = key.range(of: "\u{4}") { return String(key[r.upperBound...]) }
        return key
    }
}

/// One language's strings. Immutable, so it is Sendable.
public final class L10nCatalog: Sendable {
    enum Entry: Sendable {
        case text(String)
        case plural([L10nPlural: String])
    }

    public let language: L10nLanguage
    let map: [String: Entry]

    init(language: L10nLanguage, map: [String: Entry]) {
        self.language = language
        self.map = map
    }

    public static func english() -> L10nCatalog {
        L10nCatalog(language: L10n.languages[0], map: [:])
    }

    /// The file shipped in the app, or English if there is none or it is
    /// damaged (a damaged file is a build bug; the tests catch it).
    public static func bundled(tag: String) -> L10nCatalog {
        guard let lang = L10n.find(tag), lang.tag != "en" else { return english() }
        guard let url = Bundle.main.url(forResource: lang.tag, withExtension: "json", subdirectory: "i18n"),
              let data = try? Data(contentsOf: url),
              let cat = try? parse(language: lang, data: data) else {
            return L10nCatalog(language: lang, map: [:])
        }
        return cat
    }

    public struct LoadError: Error, Equatable {
        public let reason: String
    }

    /// Parses one language file: {"English": "translation", "{0} alerts":
    /// {"one": "...", "other": "..."}}. Keys beginning with "_" are notes.
    public static func parse(language: L10nLanguage, data: Data) throws -> L10nCatalog {
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw LoadError(reason: "not an object")
        }
        var map: [String: Entry] = [:]
        map.reserveCapacity(obj.count)
        for (k, v) in obj where !k.hasPrefix("_") {
            if let s = v as? String {
                if !s.isEmpty { map[k] = .text(s) }
            } else if let forms = v as? [String: Any] {
                var out: [L10nPlural: String] = [:]
                for (c, s) in forms {
                    guard let cat = L10nPlural(rawValue: c), let str = s as? String else {
                        throw LoadError(reason: "bad plural form \(c) in \(k)")
                    }
                    out[cat] = str
                }
                map[k] = .plural(out)
            }
        }
        return L10nCatalog(language: language, map: map)
    }

    public func tr(_ key: String) -> String {
        if case .text(let s)? = map[key] { return s }
        return L10n.stripContext(key)
    }

    public func trf(_ key: String, _ args: [Any]) -> String {
        args.isEmpty ? tr(key) : L10n.fill(tr(key), args)
    }

    public func trn(_ one: String, _ other: String, _ n: Int, _ args: [Any]) -> String {
        let cat = L10n.pluralCategory(language.tag, n)
        var pattern: String
        if case .plural(let forms)? = map[other], let p = forms[cat] ?? forms[.other] {
            pattern = p
        } else {
            pattern = L10n.stripContext(n == 1 ? one : other)
        }
        if pattern.isEmpty { pattern = L10n.stripContext(other) }
        return L10n.fill(pattern, args.isEmpty ? [n] : args)
    }

    public func num(_ v: Double, _ decimals: Int) -> String {
        let s = String(format: "%.\(max(0, min(decimals, 9)))f", v)
        let sep = L10n.decimalSeparator(language.tag)
        return sep == "." ? s : s.replacingOccurrences(of: ".", with: String(sep))
    }

    /// Every key this catalog has (for the tests).
    public var keys: [String] { Array(map.keys) }

    public func pluralForms(_ key: String) -> [L10nPlural: String]? {
        if case .plural(let f)? = map[key] { return f }
        return nil
    }

    public func text(_ key: String) -> String? {
        if case .text(let s)? = map[key] { return s }
        return nil
    }
}

/// The translation of key, with {0}, {1} ... filled from args.
public func L(_ key: String, _ args: Any...) -> String {
    L10n.shared.trf(key, args)
}

/// The plural form for n. {0} is n unless more args are given.
public func LN(_ one: String, _ other: String, _ n: Int, _ args: Any...) -> String {
    L10n.shared.trn(one, other, n, args)
}

/// A string whose English word has more than one meaning: "ctx\u{4}Free".
public func LC(_ keyWithContext: String) -> String {
    L10n.shared.tr(keyWithContext)
}

/// Marks a string kept in a table for translation without translating it
/// yet. Show it with L(value). The extractor finds N_ with a string literal.
public func N_(_ s: String) -> String { s }

/// A number with the active language's decimal separator.
public func LNum(_ v: Double, _ decimals: Int) -> String {
    L10n.shared.num(v, decimals)
}

/// A number as "%g" writes it (0.5, 1, 1.5, 10), with the active
/// language's decimal separator.
public func LNumG(_ v: Double) -> String {
    let s = String(format: "%g", v)
    let sep = L10n.decimalSeparator(L10n.shared.language.tag)
    return sep == "." ? s : s.replacingOccurrences(of: ".", with: String(sep))
}

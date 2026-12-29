import Foundation

// Translations of every user-facing string, in 120 languages.
//
// - Source strings are the English text (gettext style), as in L with "Memory".
// - Each language is one gettext PO file, i18n/<tag>.po at the repo root
//   (Weblate edits them; see WEBLATE.md), the same format as the Windows app.
//   scripts/make-app.sh turns them into Contents/Resources/i18n/<tag>.json
//   (python3 scripts/i18n.py json), which this file reads. Unreviewed
//   ("fuzzy") translations are shown too.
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
    public let rule: L10nRule
    public let decimal: Character
}

public enum L10nPlural: String, Sendable, CaseIterable {
    case zero, one, two, few, many, other
}

/// CLDR 46 cardinal plural rules for whole numbers, grouped by the languages
/// that share them. The same rules, as gettext formulas, are in each PO
/// file's header (scripts/i18n.py, PLURALS); a test checks they agree.
public enum L10nRule: String, Sendable {
    case one1, one01, other, ru, pl, cs, bcs, ro, ar, he, fil, lv, lt, sl, mk, ga, cy, mt, gd, br

    /// The categories a whole number can land in, in PO msgstr[] order.
    public var categories: [L10nPlural] {
        switch self {
        case .one1, .one01, .fil, .mk: return [.one, .other]
        case .other: return [.other]
        case .ru, .pl: return [.one, .few, .many]
        case .cs, .bcs, .ro, .lt: return [.one, .few, .other]
        case .ar, .cy: return [.zero, .one, .two, .few, .many, .other]
        case .he: return [.one, .two, .other]
        case .lv: return [.zero, .one, .other]
        case .sl, .gd: return [.one, .two, .few, .other]
        case .ga, .mt, .br: return [.one, .two, .few, .many, .other]
        }
    }

    public func category(_ number: Int) -> L10nPlural {
        let n = abs(number)
        let m10 = n % 10
        let m100 = n % 100
        let slavicFew = (2...4).contains(m10) && !(12...14).contains(m100)
        let teen = (11...19).contains(m100)
        switch self {
        case .one1:
            return n == 1 ? .one : .other
        case .one01:
            return n <= 1 ? .one : .other
        case .other:
            return .other
        case .ru:
            if m10 == 1 && m100 != 11 { return .one }
            return slavicFew ? .few : .many
        case .pl:
            if n == 1 { return .one }
            return slavicFew ? .few : .many
        case .cs:
            if n == 1 { return .one }
            return (2...4).contains(n) ? .few : .other
        case .bcs:
            if m10 == 1 && m100 != 11 { return .one }
            return slavicFew ? .few : .other
        case .ro:
            if n == 1 { return .one }
            return (n == 0 || (1...19).contains(m100)) ? .few : .other
        case .ar:
            if n == 0 { return .zero }
            if n == 1 { return .one }
            if n == 2 { return .two }
            if (3...10).contains(m100) { return .few }
            if (11...99).contains(m100) { return .many }
            return .other
        case .he:
            if n == 1 { return .one }
            return n == 2 ? .two : .other
        case .fil:
            return (n <= 3 || ![4, 6, 9].contains(m10)) ? .one : .other
        case .lv:
            if m10 == 0 || teen { return .zero }
            return (m10 == 1 && m100 != 11) ? .one : .other
        case .lt:
            if m10 == 1 && !teen { return .one }
            return (m10 >= 2 && !teen) ? .few : .other
        case .sl:
            if m100 == 1 { return .one }
            if m100 == 2 { return .two }
            return (m100 == 3 || m100 == 4) ? .few : .other
        case .mk:
            return (m10 == 1 && m100 != 11) ? .one : .other
        case .ga:
            if n == 1 { return .one }
            if n == 2 { return .two }
            if (3...6).contains(n) { return .few }
            return (7...10).contains(n) ? .many : .other
        case .cy:
            switch n {
            case 0: return .zero
            case 1: return .one
            case 2: return .two
            case 3: return .few
            case 6: return .many
            default: return .other
            }
        case .mt:
            if n == 1 { return .one }
            if n == 2 { return .two }
            if n == 0 || (3...10).contains(m100) { return .few }
            return teen ? .many : .other
        case .gd:
            if n == 1 || n == 11 { return .one }
            if n == 2 || n == 12 { return .two }
            return ((3...10).contains(n) || (13...19).contains(n)) ? .few : .other
        case .br:
            if m10 == 1 && ![11, 71, 91].contains(m100) { return .one }
            if m10 == 2 && ![12, 72, 92].contains(m100) { return .two }
            let tens = (10...19).contains(m100) || (70...79).contains(m100) || (90...99).contains(m100)
            if [3, 4, 9].contains(m10) && !tens { return .few }
            if n != 0 && n % 1_000_000 == 0 { return .many }
            return .other
        }
    }
}

public enum L10n {
    /// The 120 languages, English first: generated from
    /// scripts/i18n-languages.json, the list both apps and the translation
    /// tool share (a test checks they match).
    public static let languages: [L10nLanguage] = [
        L10nLanguage(tag: "en", native: "English", rtl: false, rule: .one1, decimal: "."),
        L10nLanguage(tag: "es", native: "Español (España)", rtl: false, rule: .one1, decimal: ","),
        L10nLanguage(tag: "es-419", native: "Español (Latinoamérica)", rtl: false, rule: .one1, decimal: "."),
        L10nLanguage(tag: "pt-BR", native: "Português (Brasil)", rtl: false, rule: .one01, decimal: ","),
        L10nLanguage(tag: "pt-PT", native: "Português (Portugal)", rtl: false, rule: .one1, decimal: ","),
        L10nLanguage(tag: "fr", native: "Français (France)", rtl: false, rule: .one01, decimal: ","),
        L10nLanguage(tag: "fr-CA", native: "Français (Canada)", rtl: false, rule: .one01, decimal: ","),
        L10nLanguage(tag: "en-GB", native: "English (UK)", rtl: false, rule: .one1, decimal: "."),
        L10nLanguage(tag: "de", native: "Deutsch", rtl: false, rule: .one1, decimal: ","),
        L10nLanguage(tag: "it", native: "Italiano", rtl: false, rule: .one1, decimal: ","),
        L10nLanguage(tag: "nl", native: "Nederlands", rtl: false, rule: .one1, decimal: ","),
        L10nLanguage(tag: "pl", native: "Polski", rtl: false, rule: .pl, decimal: ","),
        L10nLanguage(tag: "uk", native: "Українська", rtl: false, rule: .ru, decimal: ","),
        L10nLanguage(tag: "ru", native: "Русский", rtl: false, rule: .ru, decimal: ","),
        L10nLanguage(tag: "be", native: "Беларуская", rtl: false, rule: .ru, decimal: ","),
        L10nLanguage(tag: "ro", native: "Română", rtl: false, rule: .ro, decimal: ","),
        L10nLanguage(tag: "el", native: "Ελληνικά", rtl: false, rule: .one1, decimal: ","),
        L10nLanguage(tag: "cs", native: "Čeština", rtl: false, rule: .cs, decimal: ","),
        L10nLanguage(tag: "sk", native: "Slovenčina", rtl: false, rule: .cs, decimal: ","),
        L10nLanguage(tag: "hu", native: "Magyar", rtl: false, rule: .one1, decimal: ","),
        L10nLanguage(tag: "sv", native: "Svenska", rtl: false, rule: .one1, decimal: ","),
        L10nLanguage(tag: "da", native: "Dansk", rtl: false, rule: .one1, decimal: ","),
        L10nLanguage(tag: "nb", native: "Norsk bokmål", rtl: false, rule: .one1, decimal: ","),
        L10nLanguage(tag: "fi", native: "Suomi", rtl: false, rule: .one1, decimal: ","),
        L10nLanguage(tag: "is", native: "Íslenska", rtl: false, rule: .mk, decimal: ","),
        L10nLanguage(tag: "et", native: "Eesti", rtl: false, rule: .one1, decimal: ","),
        L10nLanguage(tag: "lv", native: "Latviešu", rtl: false, rule: .lv, decimal: ","),
        L10nLanguage(tag: "lt", native: "Lietuvių", rtl: false, rule: .lt, decimal: ","),
        L10nLanguage(tag: "sl", native: "Slovenščina", rtl: false, rule: .sl, decimal: ","),
        L10nLanguage(tag: "hr", native: "Hrvatski", rtl: false, rule: .bcs, decimal: ","),
        L10nLanguage(tag: "bs", native: "Bosanski", rtl: false, rule: .bcs, decimal: ","),
        L10nLanguage(tag: "sr-Latn", native: "Srpski (latinica)", rtl: false, rule: .bcs, decimal: ","),
        L10nLanguage(tag: "sr-Cyrl", native: "Српски (ћирилица)", rtl: false, rule: .bcs, decimal: ","),
        L10nLanguage(tag: "mk", native: "Македонски", rtl: false, rule: .mk, decimal: ","),
        L10nLanguage(tag: "bg", native: "Български", rtl: false, rule: .one1, decimal: ","),
        L10nLanguage(tag: "sq", native: "Shqip", rtl: false, rule: .one1, decimal: ","),
        L10nLanguage(tag: "ca", native: "Català", rtl: false, rule: .one1, decimal: ","),
        L10nLanguage(tag: "eu", native: "Euskara", rtl: false, rule: .one1, decimal: ","),
        L10nLanguage(tag: "gl", native: "Galego", rtl: false, rule: .one1, decimal: ","),
        L10nLanguage(tag: "ga", native: "Gaeilge", rtl: false, rule: .ga, decimal: "."),
        L10nLanguage(tag: "cy", native: "Cymraeg", rtl: false, rule: .cy, decimal: "."),
        L10nLanguage(tag: "gd", native: "Gàidhlig", rtl: false, rule: .gd, decimal: "."),
        L10nLanguage(tag: "br", native: "Brezhoneg", rtl: false, rule: .br, decimal: ","),
        L10nLanguage(tag: "mt", native: "Malti", rtl: false, rule: .mt, decimal: "."),
        L10nLanguage(tag: "lb", native: "Lëtzebuergesch", rtl: false, rule: .one1, decimal: ","),
        L10nLanguage(tag: "fy", native: "Frysk", rtl: false, rule: .one1, decimal: ","),
        L10nLanguage(tag: "tr", native: "Türkçe", rtl: false, rule: .one1, decimal: ","),
        L10nLanguage(tag: "az", native: "Azərbaycan dili", rtl: false, rule: .one1, decimal: ","),
        L10nLanguage(tag: "kk", native: "Қазақ тілі", rtl: false, rule: .one1, decimal: ","),
        L10nLanguage(tag: "uz", native: "Oʻzbekcha", rtl: false, rule: .one1, decimal: ","),
        L10nLanguage(tag: "ky", native: "Кыргызча", rtl: false, rule: .one1, decimal: ","),
        L10nLanguage(tag: "tk", native: "Türkmençe", rtl: false, rule: .one1, decimal: ","),
        L10nLanguage(tag: "tg", native: "Тоҷикӣ", rtl: false, rule: .one1, decimal: ","),
        L10nLanguage(tag: "tt", native: "Татарча", rtl: false, rule: .other, decimal: ","),
        L10nLanguage(tag: "mn", native: "Монгол", rtl: false, rule: .one1, decimal: "."),
        L10nLanguage(tag: "hy", native: "Հայերեն", rtl: false, rule: .one01, decimal: ","),
        L10nLanguage(tag: "ka", native: "ქართული", rtl: false, rule: .one1, decimal: ","),
        L10nLanguage(tag: "ar", native: "العربية", rtl: true, rule: .ar, decimal: "."),
        L10nLanguage(tag: "he", native: "עברית", rtl: true, rule: .he, decimal: "."),
        L10nLanguage(tag: "fa", native: "فارسی", rtl: true, rule: .one01, decimal: "."),
        L10nLanguage(tag: "ur", native: "اردو", rtl: true, rule: .one1, decimal: "."),
        L10nLanguage(tag: "ps", native: "پښتو", rtl: true, rule: .one1, decimal: "."),
        L10nLanguage(tag: "sd", native: "سنڌي", rtl: true, rule: .one1, decimal: "."),
        L10nLanguage(tag: "ckb", native: "کوردیی ناوەندی", rtl: true, rule: .one1, decimal: "."),
        L10nLanguage(tag: "ug", native: "ئۇيغۇرچە", rtl: true, rule: .one1, decimal: "."),
        L10nLanguage(tag: "kmr", native: "Kurdî (Kurmancî)", rtl: false, rule: .one1, decimal: ","),
        L10nLanguage(tag: "hi", native: "हिन्दी", rtl: false, rule: .one01, decimal: "."),
        L10nLanguage(tag: "bn", native: "বাংলা", rtl: false, rule: .one01, decimal: "."),
        L10nLanguage(tag: "pa", native: "ਪੰਜਾਬੀ", rtl: false, rule: .one01, decimal: "."),
        L10nLanguage(tag: "mr", native: "मराठी", rtl: false, rule: .one1, decimal: "."),
        L10nLanguage(tag: "gu", native: "ગુજરાતી", rtl: false, rule: .one01, decimal: "."),
        L10nLanguage(tag: "ta", native: "தமிழ்", rtl: false, rule: .one1, decimal: "."),
        L10nLanguage(tag: "te", native: "తెలుగు", rtl: false, rule: .one1, decimal: "."),
        L10nLanguage(tag: "kn", native: "ಕನ್ನಡ", rtl: false, rule: .one01, decimal: "."),
        L10nLanguage(tag: "ml", native: "മലയാളം", rtl: false, rule: .one1, decimal: "."),
        L10nLanguage(tag: "or", native: "ଓଡ଼ିଆ", rtl: false, rule: .one1, decimal: "."),
        L10nLanguage(tag: "as", native: "অসমীয়া", rtl: false, rule: .one01, decimal: "."),
        L10nLanguage(tag: "ne", native: "नेपाली", rtl: false, rule: .one1, decimal: "."),
        L10nLanguage(tag: "si", native: "සිංහල", rtl: false, rule: .one01, decimal: "."),
        L10nLanguage(tag: "kok", native: "कोंकणी", rtl: false, rule: .one1, decimal: "."),
        L10nLanguage(tag: "mai", native: "मैथिली", rtl: false, rule: .one1, decimal: "."),
        L10nLanguage(tag: "id", native: "Bahasa Indonesia", rtl: false, rule: .other, decimal: ","),
        L10nLanguage(tag: "ms", native: "Bahasa Melayu", rtl: false, rule: .other, decimal: "."),
        L10nLanguage(tag: "jv", native: "Basa Jawa", rtl: false, rule: .other, decimal: "."),
        L10nLanguage(tag: "su", native: "Basa Sunda", rtl: false, rule: .other, decimal: "."),
        L10nLanguage(tag: "vi", native: "Tiếng Việt", rtl: false, rule: .other, decimal: ","),
        L10nLanguage(tag: "th", native: "ไทย", rtl: false, rule: .other, decimal: "."),
        L10nLanguage(tag: "lo", native: "ລາວ", rtl: false, rule: .other, decimal: ","),
        L10nLanguage(tag: "km", native: "ខ្មែរ", rtl: false, rule: .other, decimal: ","),
        L10nLanguage(tag: "my", native: "မြန်မာ", rtl: false, rule: .other, decimal: "."),
        L10nLanguage(tag: "fil", native: "Filipino", rtl: false, rule: .fil, decimal: "."),
        L10nLanguage(tag: "ceb", native: "Cebuano", rtl: false, rule: .fil, decimal: "."),
        L10nLanguage(tag: "ja", native: "日本語", rtl: false, rule: .other, decimal: "."),
        L10nLanguage(tag: "ko", native: "한국어", rtl: false, rule: .other, decimal: "."),
        L10nLanguage(tag: "zh-Hans", native: "简体中文", rtl: false, rule: .other, decimal: "."),
        L10nLanguage(tag: "zh-Hant", native: "繁體中文", rtl: false, rule: .other, decimal: "."),
        L10nLanguage(tag: "mi", native: "Te Reo Māori", rtl: false, rule: .one1, decimal: "."),
        L10nLanguage(tag: "sw", native: "Kiswahili", rtl: false, rule: .one1, decimal: "."),
        L10nLanguage(tag: "am", native: "አማርኛ", rtl: false, rule: .one01, decimal: "."),
        L10nLanguage(tag: "ti", native: "ትግርኛ", rtl: false, rule: .one01, decimal: "."),
        L10nLanguage(tag: "om", native: "Afaan Oromoo", rtl: false, rule: .one1, decimal: "."),
        L10nLanguage(tag: "so", native: "Soomaali", rtl: false, rule: .one1, decimal: "."),
        L10nLanguage(tag: "ha", native: "Hausa", rtl: false, rule: .one1, decimal: "."),
        L10nLanguage(tag: "yo", native: "Yorùbá", rtl: false, rule: .other, decimal: "."),
        L10nLanguage(tag: "ig", native: "Igbo", rtl: false, rule: .other, decimal: "."),
        L10nLanguage(tag: "zu", native: "isiZulu", rtl: false, rule: .one01, decimal: "."),
        L10nLanguage(tag: "xh", native: "isiXhosa", rtl: false, rule: .one1, decimal: "."),
        L10nLanguage(tag: "af", native: "Afrikaans", rtl: false, rule: .one1, decimal: ","),
        L10nLanguage(tag: "st", native: "Sesotho", rtl: false, rule: .one1, decimal: ","),
        L10nLanguage(tag: "tn", native: "Setswana", rtl: false, rule: .one1, decimal: "."),
        L10nLanguage(tag: "nso", native: "Sesotho sa Leboa", rtl: false, rule: .one01, decimal: ","),
        L10nLanguage(tag: "rw", native: "Ikinyarwanda", rtl: false, rule: .one1, decimal: ","),
        L10nLanguage(tag: "sn", native: "chiShona", rtl: false, rule: .one1, decimal: "."),
        L10nLanguage(tag: "ny", native: "Chichewa", rtl: false, rule: .one1, decimal: "."),
        L10nLanguage(tag: "mg", native: "Malagasy", rtl: false, rule: .one01, decimal: ","),
        L10nLanguage(tag: "ln", native: "Lingála", rtl: false, rule: .one01, decimal: ","),
        L10nLanguage(tag: "wo", native: "Wolof", rtl: false, rule: .other, decimal: ","),
        L10nLanguage(tag: "qu", native: "Runasimi", rtl: false, rule: .one1, decimal: "."),
        L10nLanguage(tag: "gn", native: "Avañe'ẽ", rtl: false, rule: .one1, decimal: ","),
        L10nLanguage(tag: "ht", native: "Kreyòl ayisyen", rtl: false, rule: .one1, decimal: "."),
    ]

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
        case "fr":
            tag = rest.contains("ca") ? "fr-CA" : "fr"
        case "en":
            let british: Set<String> = ["gb", "uk", "ie", "au", "nz", "in", "za", "sg", "pk", "hk", "mt", "ng", "ke"]
            tag = rest.contains(where: { british.contains($0) }) ? "en-GB" : "en"
        case "sr":
            // Apple's plain "sr" is Cyrillic; Windows says sr-Latn or sr-Cyrl.
            tag = rest.contains("latn") ? "sr-Latn" : "sr-Cyrl"
        case "sh": tag = "sr-Latn"
        case "ku":
            tag = rest.contains(where: { ["arab", "iq", "ir"].contains($0) }) ? "ckb" : "kmr"
        case "no", "nb", "nn": tag = "nb"
        case "tl", "fil": tag = "fil"
        case "iw": tag = "he"
        case "in": tag = "id"
        case "jw": tag = "jv"
        default: tag = lang
        }
        return find(tag)
    }

    /// The plural category of the whole number n in language tag.
    public static func pluralCategory(_ tag: String, _ n: Int) -> L10nPlural {
        (find(tag)?.rule ?? .one1).category(n)
    }

    /// The categories a translation must give for tag.
    public static func requiredCategories(_ tag: String) -> Set<L10nPlural> {
        Set((find(tag)?.rule ?? .one1).categories)
    }

    /// The decimal separator people write in tag's region ("3,5 GB" in German).
    public static func decimalSeparator(_ tag: String) -> Character {
        find(tag)?.decimal ?? "."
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

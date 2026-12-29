import XCTest
@testable import MonitorCore

/// The translation engine (L10n.swift), the alert texts (AlertText.swift) and
/// the language files in i18n/.
final class L10nTests: XCTestCase {
    private func lang(_ tag: String) -> L10nLanguage {
        guard let l = L10n.find(tag) else {
            XCTFail("no language \(tag)")
            return L10n.languages[0]
        }
        return l
    }

    // MARK: Filling placeholders

    func testFillPutsArgumentsInPlace() {
        XCTAssertEqual(L10n.fill("{0} of {1} used", ["6.3 GB", "16 GB"]), "6.3 GB of 16 GB used")
        XCTAssertEqual(L10n.fill("{0} alerts", [3]), "3 alerts")
        XCTAssertEqual(L10n.fill("no placeholders", []), "no placeholders")
    }

    func testFillLetsTranslatorsReorder() {
        XCTAssertEqual(L10n.fill("{1} von {0} belegt", ["16 GB", "6,3 GB"]), "6,3 GB von 16 GB belegt")
        XCTAssertEqual(L10n.fill("{0}{0}", ["ab"]), "abab")
    }

    func testFillKeepsLiteralBraces() {
        XCTAssertEqual(L10n.fill("{{0}} is {0}", ["x"]), "{0} is x")
        XCTAssertEqual(L10n.fill("{{ and }}", []), "{ and }")
        XCTAssertEqual(L10n.fill("{{{0}}}", ["x"]), "{x}")
    }

    func testFillLeavesUnknownPlaceholders() {
        XCTAssertEqual(L10n.fill("{0} and {2}", ["a"]), "a and {2}")
        XCTAssertEqual(L10n.fill("{x} {", ["a"]), "{x} {")
    }

    func testPlaceholders() {
        XCTAssertEqual(L10n.placeholders("{1} and {0}"), [0, 1])
        XCTAssertEqual(L10n.placeholders("{0} {0} {3}"), [0, 3])
        XCTAssertEqual(L10n.placeholders("{{0}} literal"), [])
        XCTAssertEqual(L10n.placeholders("none"), [])
    }

    // MARK: Picking the language

    func testChooseMapsOSTags() {
        XCTAssertEqual(L10n.choose(["pt-PT"]).tag, "pt-PT")
        XCTAssertEqual(L10n.choose(["pt-BR"]).tag, "pt-BR")
        XCTAssertEqual(L10n.choose(["pt"]).tag, "pt-BR")
        XCTAssertEqual(L10n.choose(["es-MX"]).tag, "es-419")
        XCTAssertEqual(L10n.choose(["es-419"]).tag, "es-419")
        XCTAssertEqual(L10n.choose(["es-ES"]).tag, "es")
        XCTAssertEqual(L10n.choose(["es"]).tag, "es")
        XCTAssertEqual(L10n.choose(["zh-HK"]).tag, "zh-Hant")
        XCTAssertEqual(L10n.choose(["zh-Hant-TW"]).tag, "zh-Hant")
        XCTAssertEqual(L10n.choose(["zh-Hans-CN"]).tag, "zh-Hans")
        XCTAssertEqual(L10n.choose(["sr-Cyrl"]).tag, "sr-Cyrl")
        XCTAssertEqual(L10n.choose(["sr"]).tag, "sr-Cyrl")
        XCTAssertEqual(L10n.choose(["sr-Latn"]).tag, "sr-Latn")
        XCTAssertEqual(L10n.choose(["en-GB"]).tag, "en-GB")
        XCTAssertEqual(L10n.choose(["en-US"]).tag, "en")
        XCTAssertEqual(L10n.choose(["ku-IQ"]).tag, "ckb")
        XCTAssertEqual(L10n.choose(["ku"]).tag, "kmr")
        XCTAssertEqual(L10n.choose(["nn"]).tag, "nb")
        XCTAssertEqual(L10n.choose(["no"]).tag, "nb")
        XCTAssertEqual(L10n.choose(["iw"]).tag, "he")
        XCTAssertEqual(L10n.choose(["fr_CA"]).tag, "fr-CA")
        XCTAssertEqual(L10n.choose(["fr_BE"]).tag, "fr")
        XCTAssertEqual(L10n.choose(["de-DE@calendar=gregorian"]).tag, "de")
    }

    func testChooseFallsBackToEnglish() {
        XCTAssertEqual(L10n.choose(["xx"]).tag, "en")
        XCTAssertEqual(L10n.choose([]).tag, "en")
        XCTAssertEqual(L10n.choose(["Base"]).tag, "en")
        // The first one this app has wins.
        XCTAssertEqual(L10n.choose(["xx", "de", "fr"]).tag, "de")
    }

    /// The repo root: Tests/MonitorCoreTests/L10nTests.swift, three up.
    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    func testLanguagesMatchTheSharedList() throws {
        let data = try Data(contentsOf: repoRoot.appendingPathComponent("scripts/i18n-languages.json"))
        let object = try JSONSerialization.jsonObject(with: data)
        let rows = try XCTUnwrap(object as? [[Any]])
        XCTAssertEqual(L10n.languages.count, 120)
        XCTAssertEqual(rows.count, L10n.languages.count)
        for (row, l) in zip(rows, L10n.languages) {
            XCTAssertEqual(row[0] as? String, l.tag)
            XCTAssertEqual(row[2] as? String, l.native, l.tag)
            XCTAssertEqual(row[3] as? Bool, l.rtl, l.tag)
            XCTAssertEqual(row[4] as? String, l.rule.rawValue, l.tag)
            XCTAssertEqual(row[5] as? String, String(l.decimal), l.tag)
        }
        XCTAssertEqual(Set(L10n.languages.map(\.tag)).count, 120)
        XCTAssertEqual(Set(L10n.languages.filter(\.rtl).map(\.tag)), ["ar", "he", "fa", "ur", "ps", "sd", "ckb", "ug"])
        XCTAssertEqual(L10n.languages[0].tag, "en")
    }

    /// The Swift rules give the same category as the gettext formula in each
    /// PO header (i18n/plural-table.json, from scripts/i18n.py plural-table).
    func testPluralRulesMatchThePOHeaders() throws {
        let data = try Data(contentsOf: repoRoot.appendingPathComponent("i18n/plural-table.json"))
        let object = try JSONSerialization.jsonObject(with: data)
        let table = try XCTUnwrap(object as? [String: String])
        let initial: [L10nPlural: Character] = [.zero: "z", .one: "o", .two: "t", .few: "f", .many: "m", .other: "x"]
        for l in L10n.languages {
            let row = try XCTUnwrap(table[l.tag], l.tag)
            let want = Array(row)
            for n in 0..<want.count where initial[l.rule.category(n)] != want[n] {
                XCTFail("\(l.tag): \(n) is \(l.rule.category(n)), the PO header says \(want[n])")
                break
            }
        }
        XCTAssertEqual(L10nRule.br.category(1_000_000), .many)
    }

    // MARK: Plurals

    func testPluralCategories() {
        let cases: [(String, Int, L10nPlural)] = [
            ("en", 0, .other), ("en", 1, .one), ("en", 2, .other),
            ("ru", 1, .one), ("ru", 2, .few), ("ru", 5, .many), ("ru", 11, .many), ("ru", 21, .one),
            ("ru", 22, .few), ("ru", 0, .many), ("ru", 111, .many),
            ("pl", 1, .one), ("pl", 2, .few), ("pl", 5, .many), ("pl", 12, .many), ("pl", 21, .many), ("pl", 22, .few),
            ("ar", 0, .zero), ("ar", 1, .one), ("ar", 2, .two), ("ar", 3, .few), ("ar", 10, .few), ("ar", 11, .many),
            ("ar", 99, .many), ("ar", 100, .other), ("ar", 103, .few),
            ("fr", 0, .one), ("fr", 1, .one), ("fr", 2, .other),
            ("pt-PT", 0, .other), ("pt-PT", 1, .one), ("pt-PT", 2, .other),
            ("pt-BR", 0, .one), ("pt-BR", 1, .one), ("pt-BR", 2, .other),
            ("ro", 0, .few), ("ro", 1, .one), ("ro", 2, .few), ("ro", 19, .few), ("ro", 20, .other), ("ro", 101, .few),
            ("ro", 120, .other),
            ("fil", 1, .one), ("fil", 3, .one), ("fil", 4, .other), ("fil", 5, .one), ("fil", 6, .other), ("fil", 9, .other),
            ("fil", 10, .one), ("fil", 14, .other),
            ("he", 1, .one), ("he", 2, .two), ("he", 3, .other),
            ("ja", 1, .other), ("zh-Hans", 1, .other),
        ]
        for (tag, n, want) in cases {
            XCTAssertEqual(L10n.pluralCategory(tag, n), want, "\(tag) \(n)")
        }
    }

    func testRequiredCategoriesCoverEveryNumber() {
        for l in L10n.languages {
            let need = L10n.requiredCategories(l.tag)
            XCTAssertTrue(need.contains(.other) || need == [.one, .few, .many], "\(l.tag) has no catch-all form")
            for n in 0...1000 {
                let c = L10n.pluralCategory(l.tag, n)
                if !need.contains(c) {
                    XCTFail("\(l.tag): \(n) is \(c), which the language files need not have")
                    break
                }
            }
        }
    }

    // MARK: Catalogs

    func testEnglishIsTheIdentity() {
        let en = L10nCatalog.english()
        XCTAssertEqual(en.language.tag, "en")
        XCTAssertEqual(en.tr("Memory"), "Memory")
        XCTAssertEqual(en.tr("memory\u{4}Free"), "Free")
        XCTAssertEqual(en.trf("{0} of {1} in use", ["6.3 GB", "16 GB"]), "6.3 GB of 16 GB in use")
        XCTAssertEqual(en.trn("{0} process", "{0} processes", 1, []), "1 process")
        XCTAssertEqual(en.trn("{0} process", "{0} processes", 3, []), "3 processes")
        XCTAssertEqual(en.trn("{0} in {1} items.", "{0} in {1} items.", 1, ["2 GB", "1"]), "2 GB in 1 items.")
        XCTAssertEqual(en.num(3.5, 1), "3.5")
        XCTAssertEqual(en.num(846.4, 0), "846")
        XCTAssertTrue(en.keys.isEmpty)
    }

    func testTheAppsOwnFormatsAreUnchangedInEnglish() throws {
        try XCTSkipUnless(L10n.shared.language.tag == "en", "the test Mac's language isn't English")
        XCTAssertEqual(L("Memory"), "Memory")
        XCTAssertEqual(Format.bytes(6_764_573_491), "6.3 GB")
        XCTAssertEqual(Format.bytes(512), "512 B")
        XCTAssertEqual(Format.mbps(1_250_000), "10.0 Mbps")
        XCTAssertEqual(Format.window(30), "30 seconds")
        XCTAssertEqual(Format.window(60), "1 minute")
        XCTAssertEqual(Format.window(300), "5 minutes")
        XCTAssertEqual(LNumG(0.5), "0.5")
        XCTAssertEqual(LNumG(2), "2")
        XCTAssertEqual(OutboxText.waiting(1), "1 request is waiting to be sent.")
        XCTAssertEqual(OutboxText.waiting(2), "2 requests are waiting to be sent.")
        for c in FeedbackCategory.allCases { XCTAssertEqual(c.label, c.rawValue) }
    }

    func testParseReadsTextsPluralsAndSkipsNotes() throws {
        let json = """
            {"_note": "for translators",
             "Memory": "Память",
             "Empty": "",
             "{0} alerts": {"one": "{0} оповещение", "few": "{0} оповещения", "many": "{0} оповещений", "other": "{0} оповещения"}}
            """
        let ru = try L10nCatalog.parse(language: lang("ru"), data: Data(json.utf8))
        XCTAssertEqual(ru.tr("Memory"), "Память")
        XCTAssertNil(ru.text("_note"))
        XCTAssertEqual(ru.tr("Empty"), "Empty", "an empty translation falls back to English")
        XCTAssertEqual(ru.tr("Not translated"), "Not translated")
        XCTAssertEqual(ru.trn("{0} alert", "{0} alerts", 1, []), "1 оповещение")
        XCTAssertEqual(ru.trn("{0} alert", "{0} alerts", 3, []), "3 оповещения")
        XCTAssertEqual(ru.trn("{0} alert", "{0} alerts", 5, []), "5 оповещений")
        XCTAssertEqual(ru.trn("{0} alert", "{0} alerts", 21, []), "21 оповещение")
        XCTAssertEqual(ru.pluralForms("{0} alerts")?.count, 4)
    }

    func testParseRefusesDamagedFiles() {
        XCTAssertThrowsError(try L10nCatalog.parse(language: lang("de"), data: Data("[1, 2]".utf8)))
        XCTAssertThrowsError(try L10nCatalog.parse(language: lang("de"), data: Data(#"{"a": {"lots": "x"}}"#.utf8)))
        XCTAssertThrowsError(try L10nCatalog.parse(language: lang("de"), data: Data("not json".utf8)))
    }

    func testDecimalSeparator() throws {
        let ru = try L10nCatalog.parse(language: lang("ru"), data: Data("{}".utf8))
        XCTAssertEqual(ru.num(3.5, 1), "3,5")
        let ja = try L10nCatalog.parse(language: lang("ja"), data: Data("{}".utf8))
        XCTAssertEqual(ja.num(3.5, 1), "3.5")
        XCTAssertEqual(L10n.decimalSeparator("de"), ",")
        XCTAssertEqual(L10n.decimalSeparator("en"), ".")
        XCTAssertEqual(L10n.decimalSeparator("hi"), ".")
    }

    // MARK: Alert texts

    func testAlertPartsMatchTheStoredEnglish() {
        XCTAssertEqual(AlertText.parts(AlertText.memoryTitle, "Memory use is 85%, over your 80% limit") ?? [], ["85%", "80"])
        XCTAssertEqual(AlertText.parts(AlertText.spikeTitle, "macOS swap files grew by 8.0 GB in 30 seconds") ?? [],
                       ["macOS swap files", "8.0 GB", "30 seconds"])
        // A name may hold the words that follow it.
        XCTAssertEqual(AlertText.parts(AlertText.spikeTitle, "Stuff in a box grew by 1.0 GB in 5 minutes") ?? [],
                       ["Stuff in a box", "1.0 GB", "5 minutes"])
        XCTAssertEqual(AlertText.parts(AlertText.storageTitle, "Macintosh HD is 93% full") ?? [], ["Macintosh HD", "93%"])
        XCTAssertEqual(AlertText.parts(AlertText.cpuSpikeTitle, AlertText.cpuSpikeTitle) ?? ["x"], [])
        XCTAssertNil(AlertText.parts(AlertText.memoryTitle, "Something else"))
        XCTAssertNil(AlertText.parts(AlertText.storageTitle, " is 93% full"), "a part can't be empty")
        XCTAssertNil(AlertText.parts("{0}{1}", "ab"), "two parts side by side can't be told apart")
        XCTAssertEqual(AlertText.parts("{1} before {0}", "b before a") ?? [], ["a", "b"])
    }

    func testAlertTextIsUnchangedInEnglish() throws {
        try XCTSkipUnless(L10n.shared.language.tag == "en", "the test Mac's language isn't English")
        let t = "Macintosh HD grew by 10.3 GB in 1 minute"
        XCTAssertEqual(AlertText.title(.storageSpike, t), t)
        XCTAssertEqual(AlertText.title(.memory, "Not one of ours"), "Not one of ours")
        XCTAssertEqual(AlertText.value("Macintosh HD, 12.0 GB free"), "Macintosh HD, 12.0 GB free")
        XCTAssertEqual(AlertText.value("Chrome"), "Chrome")
        XCTAssertEqual(AlertText.label("Free"), "Free")
        XCTAssertEqual(AlertText.label("Free RAM now"), "Free RAM now")
        XCTAssertEqual(AlertText.label("Something new"), "Something new")
    }

    // MARK: The language files

    /// The app's language files as the build makes them from i18n/*.po:
    /// python3 scripts/i18n.py json build/i18n-json (CI runs it first).
    private var i18nDir: URL {
        repoRoot.appendingPathComponent("build/i18n-json", isDirectory: true)
    }

    private func readJSON(_ url: URL) -> [String: Any]? {
        guard let d = try? Data(contentsOf: url) else { return nil }
        return (try? JSONSerialization.jsonObject(with: d)) as? [String: Any]
    }

    /// Every language file has the strings of messages.pot, of the same kind,
    /// with the same placeholders, every plural form the language needs, no
    /// empty text and nothing extra.
    func testEveryLanguageFileMatchesTheSource() throws {
        guard let source = readJSON(i18nDir.appendingPathComponent("_source.json")) else {
            throw XCTSkip("run python3 scripts/i18n.py json build/i18n-json first (CI does)")
        }
        XCTAssertGreaterThan(source.count, 100, "source.json looks too small")
        for l in L10n.languages.dropFirst() {
            let url = i18nDir.appendingPathComponent("\(l.tag).json")
            guard FileManager.default.fileExists(atPath: url.path) else {
                XCTFail("\(l.tag): i18n/\(l.tag).po is missing")
                continue
            }
            guard let file = readJSON(url) else {
                XCTFail("\(l.tag): i18n/\(l.tag).json isn't a JSON object")
                continue
            }
            if let data = try? Data(contentsOf: url) {
                XCTAssertNoThrow(try L10nCatalog.parse(language: l, data: data), "\(l.tag): the app can't load it")
            }
            var problems: [String] = []
            // A new string may wait for its translations (English is shown),
            // but a language with more than a tenth missing is broken.
            // python3 scripts/i18n.py check --strict requires all of them.
            var untranslated = 0
            for (key, entry) in source {
                let plural = (entry as? [String: Any])?["plural"] as? Bool == true
                let want = L10n.placeholders(key)
                guard let value = file[key] else {
                    untranslated += 1
                    continue
                }
                if plural {
                    guard let forms = value as? [String: Any] else {
                        problems.append("needs plural forms: \(key)")
                        continue
                    }
                    let have = Set(forms.keys.compactMap { L10nPlural(rawValue: $0) })
                    if have.count != forms.count { problems.append("unknown plural form: \(key)") }
                    let lacking = L10n.requiredCategories(l.tag).subtracting(have)
                    if !lacking.isEmpty { problems.append("plural forms missing \(lacking.map(\.rawValue).sorted()): \(key)") }
                    for (cat, any) in forms {
                        guard let form = any as? String, !form.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                            problems.append("empty \(cat) form: \(key)")
                            continue
                        }
                        let got = L10n.placeholders(form)
                        // "zero" and "two" may spell the number out instead of {0}.
                        let mayLack: Set<Int> = (cat == "zero" || cat == "two") ? [0] : []
                        let extra = Set(got).subtracting(want)
                        let lost = Set(want).subtracting(got).subtracting(mayLack)
                        if !extra.isEmpty || !lost.isEmpty { problems.append("\(cat) placeholders \(got) != \(want): \(key)") }
                    }
                } else {
                    guard let text = value as? String else {
                        problems.append("should be text, not plural forms: \(key)")
                        continue
                    }
                    if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { problems.append("empty: \(key)") }
                    if L10n.placeholders(text) != want { problems.append("placeholders \(L10n.placeholders(text)) != \(want): \(key)") }
                }
            }
            if untranslated * 10 > source.count {
                problems.append("\(untranslated) of \(source.count) strings untranslated")
            }
            for key in file.keys where !key.hasPrefix("_") && source[key] == nil {
                problems.append("extra key, not in messages.pot: \(key)")
            }
            if !problems.isEmpty {
                XCTFail("\(l.tag): \(problems.count) problems, first: " + problems.sorted().prefix(10).joined(separator: " | "))
            }
        }
    }

    /// Every key of messages.pot is one the extractor can find again: no
    /// interpolation, and the context marker only in context keys.
    func testSourceKeysAreClean() throws {
        guard let source = readJSON(i18nDir.appendingPathComponent("_source.json")) else {
            throw XCTSkip("run python3 scripts/i18n.py json build/i18n-json first (CI does)")
        }
        for key in source.keys {
            XCTAssertFalse(key.contains("\\("), "interpolation in a key: \(key)")
            XCTAssertFalse(key.isEmpty)
            if let r = key.range(of: "\u{4}") {
                XCTAssertFalse(key[r.upperBound...].isEmpty, "a context key with no word: \(key)")
            }
        }
    }
}

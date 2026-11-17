import XCTest
@testable import Deskwoot

/// The string lookup: every key in every language, arguments, du and Sie,
/// language resolution and the sentence helpers (design 3.7, 3.8).
final class StringsTests: XCTestCase {
    func testEveryKeyExistsInEveryLanguage() {
        for language in Strings.languages {
            let strings = Strings(locale: language)
            XCTAssertEqual(strings.language, language)
            for key in L.allCases {
                let value = strings(key)
                XCTAssertNotEqual(value, key.rawValue, "\(language): \(key.rawValue) is missing")
                XCTAssertFalse(value.isEmpty, "\(language): \(key.rawValue) is empty")
            }
        }
    }

    func testArgumentsFillInEveryLanguage() {
        for language in Strings.languages {
            let strings = Strings(locale: language)
            let joined = strings(.agentJoined, "Priya")
            XCTAssertTrue(joined.contains("Priya"), "\(language): \(joined)")
            XCTAssertFalse(joined.contains("%"), "\(language): \(joined)")
            let results = strings(.resultsFor, "3", "refund")
            XCTAssertTrue(results.contains("3") && results.contains("refund"), "\(language): \(results)")
            XCTAssertFalse(results.contains("%"), "\(language): \(results)")
            let rate = strings(.csatRateAria, "2", "5")
            XCTAssertTrue(rate.contains("2") && rate.contains("5"), "\(language): \(rate)")
            // Numbers stay Western digits: they go in as text.
            XCTAssertTrue(strings(.queuePosition, "12").contains("12"), language)
        }
    }

    func testEveryTemplateHasOnlyArgumentsItIsGiven() {
        for language in Strings.languages {
            let strings = Strings(locale: language)
            for key in L.allCases {
                let filled = strings(key, "A", "B")
                XCTAssertFalse(filled.contains("%1$@") || filled.contains("%2$@") || filled.contains("%@"), "\(language) \(key.rawValue): \(filled)")
            }
        }
    }

    func testGermanFormOfAddress() {
        let du = Strings(locale: "de", formOfAddress: "du")
        let sie = Strings(locale: "de-DE", formOfAddress: "sie")
        XCTAssertFalse(du.formal)
        XCTAssertTrue(sie.formal)
        XCTAssertEqual(du(.writeToUs), "Schreib uns")
        XCTAssertEqual(sie(.writeToUs), "Schreiben Sie uns")
        XCTAssertEqual(sie(.emailPlaceholder), "name@beispiel.de")
        // The SDK's own texts address nobody: the same in both.
        XCTAssertEqual(du(.notSent), sie(.notSent))
        // Sie only changes German.
        XCTAssertFalse(Strings(locale: "fr", formOfAddress: "sie").formal)
    }

    func testLanguageResolution() {
        XCTAssertEqual(Strings.resolve(nil), "en")
        XCTAssertEqual(Strings.resolve(""), "en")
        XCTAssertEqual(Strings.resolve("de-AT"), "de")
        XCTAssertEqual(Strings.resolve("pt"), "pt-BR")
        XCTAssertEqual(Strings.resolve("pt_PT"), "pt-BR")
        XCTAssertEqual(Strings.resolve("pt-br"), "pt-BR")
        XCTAssertEqual(Strings.resolve("zh-Hant-TW"), "zh-Hans")
        XCTAssertEqual(Strings.resolve("ar-SA"), "ar")
        XCTAssertEqual(Strings.resolve("es-419"), "es")
        XCTAssertEqual(Strings.resolve("ko"), "en")
        XCTAssertTrue(Strings(locale: "ar").isRightToLeft)
        XCTAssertFalse(Strings(locale: "he").isRightToLeft, "Hebrew is not a widget language: English, left to right")
        XCTAssertEqual(Strings(locale: "pt-BR")(.writeToUs), "Escreva para nós")
    }

    func testSentenceHelpers() {
        let en = Strings(locale: "en")
        XCTAssertEqual(en.sentence("The team usually in a few minutes"), "The team usually in a few minutes.")
        XCTAssertEqual(en.sentence("Fynn answers right away."), "Fynn answers right away.")
        XCTAssertEqual(en.twoSentences("A.", "B."), "A. B.")
        XCTAssertEqual(en.withoutFullStop("Fynn answers right away."), "Fynn answers right away")
        let ja = Strings(locale: "ja")
        XCTAssertFalse(ja.twoSentences("A。", "B。").contains(" "), "no space between Japanese sentences")
    }

    func testPlaceholderFillOrderFollowsTheNumbers() {
        XCTAssertEqual(Strings.fill("%2$@ / %1$@", ["a", "b"]), "b / a")
        XCTAssertEqual(Strings.fill("100%% sure", []), "100% sure")
    }
}

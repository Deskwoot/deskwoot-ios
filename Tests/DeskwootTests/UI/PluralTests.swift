import XCTest
@testable import Deskwoot

/// The unread count in each language's plural forms (CLDR cardinal rules
/// for whole numbers), as the launcher and the conversation rows say it.
final class PluralTests: XCTestCase {
    private func categories(_ language: String, _ counts: [Int]) -> [Strings.PluralCategory] {
        counts.map { Strings.pluralCategory($0, language: language) }
    }

    func testEveryLanguageFollowsCLDR() {
        XCTAssertEqual(categories("ar", [0, 1, 2, 3, 10, 11, 99, 100, 102, 103, 111, 1000]),
                       [.zero, .one, .two, .few, .few, .many, .many, .other, .other, .few, .many, .other])
        for language in ["en", "de"] {
            XCTAssertEqual(categories(language, [0, 1, 2, 5, 1_000_000]), [.other, .one, .other, .other, .other], language)
        }
        for language in ["fr", "pt-BR"] {
            XCTAssertEqual(categories(language, [0, 1, 2, 1_000_000]), [.one, .one, .other, .many], language)
        }
        for language in ["es", "it"] {
            XCTAssertEqual(categories(language, [0, 1, 2, 1_000_000]), [.other, .one, .other, .many], language)
        }
        XCTAssertEqual(categories("hi", [0, 1, 2]), [.one, .one, .other])
        for language in ["ja", "zh-Hans"] {
            XCTAssertEqual(categories(language, [0, 1, 2, 11]), [.other, .other, .other, .other], language)
        }
    }

    func testArabicSaysEachForm() {
        let arabic = Strings(locale: "ar")
        XCTAssertEqual(arabic.unreadCount(1), "رسالة جديدة واحدة")
        XCTAssertEqual(arabic.unreadCount(2), "رسالتان جديدتان")
        XCTAssertEqual(arabic.unreadCount(3), "3 رسائل جديدة")
        XCTAssertEqual(arabic.unreadCount(11), "11 رسالة جديدة")
        XCTAssertEqual(arabic.unreadCount(100), "100 رسالة جديدة")
    }

    func testEveryLanguageHasEveryFormWithItsCount() {
        for language in Strings.languages {
            let strings = Strings(locale: language)
            for count in [1, 2, 3, 11, 100, 1_000_000] {
                let text = strings.unreadCount(count)
                XCTAssertFalse(text.contains("%"), "\(language) \(count): \(text)")
                XCTAssertFalse(text.hasPrefix("unreadCount"), "\(language) \(count)")
                if !(language == "ar" && count <= 2) {
                    XCTAssertTrue(text.contains(String(count)), "\(language) \(count): \(text)")
                }
            }
        }
        XCTAssertEqual(Strings(locale: "en").unreadCount(1), "1 new message")
        XCTAssertEqual(Strings(locale: "fr").unreadCount(1), "1 nouveau message")
        XCTAssertEqual(Strings(locale: "es").unreadCount(4), "4 mensajes nuevos")
    }
}

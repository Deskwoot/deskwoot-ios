import XCTest
@testable import Deskwoot

final class ConfigDecodingTests: XCTestCase {
    func testEmptyConfigTakesTheWebDefaults() {
        let config = WidgetConfig(json: .object([:]))
        XCTAssertEqual(config.brandColor, "#2563eb")
        XCTAssertEqual(config.widgetTheme, "light")
        XCTAssertEqual(config.widgetDesign, "klartext")
        XCTAssertTrue(config.widgetSounds)
        XCTAssertTrue(config.showBranding)
        // No name at all: the UI says "Support" in the visitor's language.
        XCTAssertEqual(config.businessName, "")
        XCTAssertEqual(config.inboxName, "")
        XCTAssertEqual(People(config: config, fallbackName: Strings(locale: "de")(.support)).businessName, "Support")
        XCTAssertEqual(People(config: config, fallbackName: Strings(locale: "fr")(.support)).businessName, Strings(locale: "fr")(.support))
        XCTAssertEqual(People(config: config, fallbackName: Strings(locale: "ja")(.support)).businessName, Strings(locale: "ja")(.support))
        XCTAssertNil(config.greeting)
        XCTAssertEqual(config.greetingButtons, [])
        XCTAssertEqual(config.replyTime, "in_a_few_minutes")
        XCTAssertEqual(config.formOfAddress, "du")
        XCTAssertEqual(config.widgetLocale, "auto")
        XCTAssertFalse(config.preChatFormEnabled)
        XCTAssertFalse(config.emailCollectEnabled)
        XCTAssertTrue(config.available)
        XCTAssertFalse(config.featureFilePicker)
        XCTAssertEqual(config.allowedFileTypes, ["image/*", "application/pdf", "text/*"])
        XCTAssertEqual(config.maxUploadBytes, 5 * 1024 * 1024)
        XCTAssertFalse(config.continuousChat)
        XCTAssertTrue(config.allowMessagesAfterResolved)
        XCTAssertEqual(config.csat, .off)
        XCTAssertFalse(config.botActive)
        XCTAssertFalse(config.helpCenterEnabled)
        XCTAssertNil(config.helpCenterBaseUrl)
        XCTAssertEqual(config.featuredArticles, [])
    }

    func testUnknownFieldsAreIgnoredAndKnownOnesRead() {
        let json: JSONValue = [
            "brandColor": "#ff0000",
            "businessName": "  Acme GmbH ",
            "inboxName": "Web",
            "widgetDesign": "direkt",
            "widgetTheme": "dark",
            "somethingNew": ["nested": [1, 2, 3]],
            "greeting": "Hallo!",
            "greetingButtons": ["Order", "  ", "Refund"],
            "formOfAddress": "sie",
            "widgetLocale": "de",
            "continuousChat": false,
            "persistentConversations": true,
            "maxUploadBytes": -5,
            "csat": ["enabled": true, "ratingStyle": "GLITTER", "promptText": "How did we do?"],
            "bot": ["enabled": true, "agentBotId": "b1", "name": "Fynn", "mode": "SUPPORT"],
            "letBotCollectPreChatFields": true,
            "featuredArticles": [["id": "a1", "title": "Refunds", "slug": "refunds", "description": nil], ["id": 7]],
            "helpCenterBaseUrl": nil,
        ]
        let config = WidgetConfig(json: json)
        XCTAssertEqual(config.brandColor, "#ff0000")
        XCTAssertEqual(config.businessName, "Acme GmbH")
        XCTAssertEqual(config.widgetDesign, "direkt")
        XCTAssertEqual(config.widgetTheme, "dark")
        XCTAssertEqual(config.greetingButtons, ["Order", "Refund"])
        XCTAssertEqual(config.formOfAddress, "sie")
        XCTAssertTrue(config.continuousChat, "the older flag alone means continuous chat")
        XCTAssertEqual(config.maxUploadBytes, WidgetConfig.defaultMaxUploadBytes)
        XCTAssertEqual(config.csat.ratingStyle, .stars, "unknown styles read as stars")
        XCTAssertEqual(config.csat.promptText, "How did we do?")
        XCTAssertTrue(config.botActive)
        XCTAssertTrue(config.botCollectsFields)
        XCTAssertEqual(config.featuredArticles.map(\.slug), ["refunds"])
        XCTAssertEqual(config.raw, json)
    }

    func testUnknownDesignFallsBackToKlartextAndBusinessNameToInboxName() {
        let config = WidgetConfig(json: ["widgetDesign": "fancy", "inboxName": "Web"])
        XCTAssertEqual(config.widgetDesign, "klartext")
        XCTAssertEqual(config.businessName, "Web")
    }

    func testPreChatFieldsAsObjectOrLegacyArray() {
        let field: JSONValue = [
            "name": "plan", "type": "select", "label": "Tarif", "required": true,
            "options": ["basic", "pro"], "optionLabels": ["Basis"],
        ]
        let modern = WidgetConfig(json: ["preChatFormFields": ["fields": [field, ["type": "text"]]]])
        let legacy = WidgetConfig(json: ["preChatFormFields": [field]])
        XCTAssertEqual(modern.preChatFields.count, 1, "a field without a name is dropped")
        XCTAssertEqual(modern.preChatFields, legacy.preChatFields)
        let plan = modern.preChatFields[0]
        XCTAssertEqual(plan.type, .select)
        XCTAssertEqual(plan.options, ["basic", "pro"])
        XCTAssertNil(plan.optionLabels, "labels count only when there is one per option")
        XCTAssertTrue(plan.required)
    }

    func testAcceptsMimeTypesByPattern() {
        let config = WidgetConfig(json: ["allowedFileTypes": ["image/*", "application/pdf", "text.*"]])
        XCTAssertTrue(config.accepts(mimeType: "image/png"))
        XCTAssertTrue(config.accepts(mimeType: "application/pdf"))
        XCTAssertFalse(config.accepts(mimeType: "video/mp4"))
    }
}

import Foundation

/// The inbox's satisfaction survey (spec A3.2).
struct CsatConfig: Sendable, Equatable {
    enum RatingStyle: String, Sendable {
        case stars = "STARS"
        case hearts = "HEARTS"
        case fire = "FIRE"
        case smileys = "SMILEYS"
    }

    /// Already includes the plan check (Business and up).
    let enabled: Bool
    /// Every style sends an integer rating 1 to 5; unknown styles are stars.
    let ratingStyle: RatingStyle
    /// The owner's own title, untranslated; nil: the SDK's default text.
    let promptText: String?

    static let off = CsatConfig(enabled: false, ratingStyle: .stars, promptText: nil)

    static func parse(_ json: JSONValue?) -> CsatConfig {
        guard let json else { return .off }
        return CsatConfig(
            enabled: json["enabled"]?.isTrue ?? false,
            ratingStyle: json["ratingStyle"]?.stringValue.flatMap(RatingStyle.init(rawValue:)) ?? .stars,
            promptText: json["promptText"]?.text
        )
    }
}

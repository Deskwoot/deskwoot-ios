import Foundation

/// The steps before a new visitor's first message (spec 7.1, C4).
enum PreChatGate {
    /// What the visitor answered; it rides on the first message and is
    /// cleared once that send succeeded (spec C4.5).
    struct Values: Sendable, Equatable {
        var name: String?
        var email: String?
        var phone: String?
        /// Every other form answer, keyed by field name.
        var formValues: [String: String] = [:]

        /// The answers as fields of the message body: `name`, `email` and
        /// `phone` at the top level, everything else in `preChatFormValues`.
        var bodyFields: [String: JSONValue] {
            var body: [String: JSONValue] = [:]
            if let name { body["name"] = .string(name) }
            if let email { body["email"] = .string(email) }
            if let phone { body["phone"] = .string(phone) }
            if !formValues.isEmpty { body["preChatFormValues"] = .object(formValues.mapValues(JSONValue.string)) }
            return body
        }
    }

    /// Why a form answer is not accepted (spec C4.2).
    enum FieldError: String, Sendable, Equatable {
        case required
        case invalidEmail = "invalid_email"
        case blockedEmail = "blocked_email"
    }

    struct Context {
        var config: WidgetConfig
        var verified: Bool
        var contactExists: Bool
        /// No messages and no conversation id, or a forced new conversation.
        var fresh: Bool
        var emailKnown: Bool
        /// Answers collected and not sent yet: no step.
        var collected: Bool
        /// The server refused the first message for missing fields.
        var serverAsked: Bool
        /// The server refused the first message without an email
        /// (`email_required`).
        var serverAskedEmail: Bool = false
    }

    /// Which step comes first (`gateBeforeChat`, spec C4.1).
    static func gate(_ context: Context) -> ThreadGate {
        let config = context.config
        if context.collected { return .none }
        // The server said it needs an email first: the email step, whatever
        // the config says.
        if context.serverAskedEmail { return .emailCollect }
        // The bot asks in the thread.
        if config.botCollectsFields { return .none }
        let formFields = config.preChatFormEnabled ? config.preChatFields : []
        guard !formFields.isEmpty || config.emailCollectEnabled else { return .none }
        // A verified user, or a known contact in a thread that already runs,
        // skips the step. A stored anonymous identity alone is not trusted
        // for an empty thread.
        if !context.serverAsked {
            if context.verified { return .none }
            if context.contactExists && !context.fresh { return .none }
        }
        // A form switched on without fields counts as no form.
        if !formFields.isEmpty {
            let asked = context.emailKnown ? formFields.filter { !$0.isEmail } : formFields
            return asked.isEmpty ? .none : .preChatForm(fields: asked)
        }
        if config.emailCollectEnabled && !context.emailKnown { return .emailCollect }
        return .none
    }

    /// Checks the form's answers: required fields need text, an email field
    /// with a value needs a valid address.
    static func validate(_ values: [String: String], fields: [PreChatField]) -> [String: FieldError] {
        var errors: [String: FieldError] = [:]
        for field in fields {
            let value = (values[field.name] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if value.isEmpty {
                if field.required { errors[field.name] = .required }
                continue
            }
            if field.isEmail {
                switch EmailCheck.check(value) {
                case .valid: break
                case .invalid: errors[field.name] = .invalidEmail
                case .blocked: errors[field.name] = .blockedEmail
                }
            }
        }
        return errors
    }

    /// Splits form answers by field name: `name`, `email`, `phone` go top
    /// level, the rest into `preChatFormValues` (spec C4.5). Every answer is
    /// trimmed; an empty one is left out.
    static func values(fromForm answers: [String: String]) -> Values {
        var values = Values()
        for (key, raw) in answers {
            let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty else { continue }
            switch key {
            case "name": values.name = value
            case "email": values.email = value
            case "phone": values.phone = value
            default: values.formValues[key] = value
            }
        }
        return values
    }
}

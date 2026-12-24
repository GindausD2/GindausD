import Foundation

/// Only an explicit, short personal statement can become a proposal. Complex
/// changes need the full review UI. Never parse a model response as a command.
enum IslandFactCommand: Equatable {
    case propose(key: String, value: String)
    case reviewInApp

    static func parse(_ phrase: String) -> Self? {
        let text = MemoryIdentity.withoutGreeting(phrase).trimmingCharacters(in: .whitespacesAndNewlines)
        let options: String.CompareOptions = [.regularExpression, .caseInsensitive]
        guard let start = text.range(of: #"^(?:max[, ]+)?(?:please )?remember\b[ ,]*"#, options: options) else { return nil }
        let rest = String(text[start.upperBound...])
        guard rest.utf16.count <= 160,
              let prefix = rest.range(of: #"^(?:that )?my +"#, options: options),
              let separator = rest.range(of: #" +is +"#, options: options, range: prefix.upperBound..<rest.endIndex)
        else { return .reviewInApp }
        let key = String(rest[prefix.upperBound..<separator.lowerBound])
        var value = String(rest[separator.upperBound...]).trimmingCharacters(in: .whitespaces)
        if value.last == "." { value.removeLast() }
        let reserved = ["password", "passcode", "pin", "secret", "credit card", "api key", "token",
                        "recovery phrase", "security code", "social security", "project", "confirm", "cancel"]
        guard !MemoryIdentity.key(key).isEmpty, !MemoryIdentity.normalize(value).isEmpty,
              key.utf16.count <= 40, value.utf16.count <= 64,
              rest.rangeOfCharacter(from: .controlCharacters) == nil,
              !reserved.contains(where: { MemoryIdentity.mentions($0, in: rest) }),
              !rest.contains("?"), !rest.contains("!"), !value.contains(". ") else { return .reviewInApp }
        return .propose(key: key, value: value)
    }

    static func confirms(_ phrase: String) -> Bool {
        ["confirm", "confirm save"].contains(MemoryIdentity.normalize(phrase))
    }
}

import Foundation

enum LocalWeatherRequest {
    static func recognizes(_ input: String) -> Bool {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...180).contains(text.count) else { return false }
        let prefix = #"^(?:hey\s+)?(?:max\b[,:!]?\s+)?(?:(?:can|could|would)\s+you\s+)?(?:please\s+)?"#
        let question = #"(?:(?:(?:what|how)(?:['’]s| is|s)\s+(?:the\s+)?)|(?:(?:check|show me|tell me|get)\s+(?:the\s+)?))?(?:current\s+)?(?:weather(?:\s+like)?|temperature)"#
        let location = #"(?:\s+(?:(?:in|at|for)\s+)?(?:outside|here|near me|around me|my (?:current )?location))?"#
        let suffix = #"(?:\s+(?:today|right now|now))?(?:,?\s+please)?\s*[.!?]*$"#
        return text.range(of: prefix + question + location + suffix,
                          options: [.regularExpression, .caseInsensitive]) != nil
    }
}

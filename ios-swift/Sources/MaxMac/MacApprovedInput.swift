import AppKit
import ApplicationServices
import CryptoKit

@MainActor
struct MacApprovedInput: Identifiable {
    enum Operation {
        case calculatorDigit
        case insertText(String)

        var bundleID: String {
            switch self {
            case .calculatorDigit: "com.apple.calculator"
            case .insertText: "com.apple.TextEdit"
            }
        }

        var selectionError: String {
            switch self {
            case .calculatorDigit: "Choose a digit button in Calculator with Accessibility enabled."
            case .insertText: "Place the caret in an editable TextEdit document, then hover over its text area."
            }
        }
    }

    let id = UUID()
    let title: String
    let operation: Operation
    private let point: CGPoint
    private let primaryTop: CGFloat
    private let element: AXUIElement
    private let pid: pid_t
    private let caret: Int?
    private let originalDigest: SHA256.Digest?
    private let expires = ContinuousClock.now + .seconds(30)

    static func select(_ operation: Operation, at point: CGPoint, primaryTop: CGFloat) -> Self? {
        guard AXIsProcessTrusted(), let element = MacAccessibilityBounds.hit(at: point, primaryTop: primaryTop) else { return nil }
        var pid: pid_t = 0
        guard AXUIElementGetPid(element, &pid) == .success, isBuiltInApp(pid: pid, operation: operation) else { return nil }

        switch operation {
        case .calculatorDigit:
            guard let digit = digitLabel(element) else { return nil }
            return Self(title: "Press \(digit) in Calculator", operation: operation, point: point,
                        primaryTop: primaryTop, element: element, pid: pid, caret: nil, originalDigest: nil)
        case .insertText(let text):
            guard !text.isEmpty, text.utf16.count <= 1000,
                  let current = editState(element, pid: pid) else { return nil }
            return Self(title: "Insert this text in TextEdit", operation: operation, point: point,
                        primaryTop: primaryTop, element: element, pid: pid, caret: current.caret,
                        originalDigest: SHA256.hash(data: Data(current.text.utf8)))
        }
    }

    func perform() -> (verified: Bool, message: String) {
        guard ContinuousClock.now < expires, AXIsProcessTrusted(),
              Self.isBuiltInApp(pid: pid, operation: operation),
              NSScreen.screens.first?.frame.maxY == primaryTop,
              let hit = MacAccessibilityBounds.hit(at: point, primaryTop: primaryTop), CFEqual(hit, element) else {
            return (false, "The approved target changed or expired. Choose it again.")
        }

        switch operation {
        case .calculatorDigit:
            guard let digit = Self.digitLabel(element), title == "Press \(digit) in Calculator" else {
                return (false, "The Calculator button changed. Choose it again.")
            }
            let status = AXUIElementPerformAction(element, kAXPressAction as CFString)
            return status == .success
                ? (true, "macOS accepted the press. Check Calculator for the result.")
                : (false, "macOS did not accept the Calculator press.")
        case .insertText(let insertion):
            guard let current = Self.editState(element, pid: pid), caret == current.caret,
                  originalDigest == SHA256.hash(data: Data(current.text.utf8)) else {
                return (false, "The TextEdit document or caret changed. Choose it again.")
            }
            let expected = (current.text as NSString).replacingCharacters(
                in: NSRange(location: current.caret, length: 0), with: insertion)
            let status = AXUIElementSetAttributeValue(element, kAXSelectedTextAttribute as CFString, insertion as CFString)
            guard status == .success else { return (false, "macOS did not accept the TextEdit insertion.") }
            let actual = MacAccessibilityBounds.value(element, kAXValueAttribute) as? String
            return actual == expected
                ? (true, "TextEdit contains the approved insertion.")
                : (false, "macOS accepted the insertion, but Max couldn’t verify the result. Check TextEdit before retrying.")
        }
    }

    private static func isBuiltInApp(pid: pid_t, operation: Operation) -> Bool {
        guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated,
              app.bundleIdentifier == operation.bundleID, let path = app.bundleURL?.path else { return false }
        return path.hasPrefix("/System/Applications/")
    }

    private static func digitLabel(_ element: AXUIElement) -> String? {
        guard (MacAccessibilityBounds.value(element, kAXRoleAttribute) as? String) == kAXButtonRole else { return nil }
        let label = (MacAccessibilityBounds.value(element, kAXTitleAttribute) as? String)
            ?? (MacAccessibilityBounds.value(element, kAXDescriptionAttribute) as? String)
        let english = ["zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine"]
        guard let label else { return nil }
        if let index = english.firstIndex(of: label.lowercased()) { return String(index) }
        return label.count == 1 && "0123456789".contains(label) ? label : nil
    }

    private static func editState(_ element: AXUIElement, pid: pid_t) -> (text: String, caret: Int)? {
        let app = AXUIElementCreateApplication(pid)
        guard let focused = MacAccessibilityBounds.value(app, kAXFocusedUIElementAttribute), CFEqual(focused, element),
              (MacAccessibilityBounds.value(element, kAXRoleAttribute) as? String) == kAXTextAreaRole,
              let value = MacAccessibilityBounds.axValue(element, kAXSelectedTextRangeAttribute, type: .cfRange),
              let text = MacAccessibilityBounds.value(element, kAXValueAttribute) as? String else { return nil }
        var range = CFRange(location: 0, length: 0)
        guard AXValueGetValue(value, .cfRange, &range), range.length == 0,
              range.location >= 0, range.location <= text.utf16.count else { return nil }
        return (text, range.location)
    }
}

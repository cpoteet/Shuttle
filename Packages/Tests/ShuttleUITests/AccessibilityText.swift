import AppKit
import Testing

/// The texts and labels VoiceOver reads in a hosted view.
@MainActor
enum AccessibilityText {
    /// The first reading that `isReady` accepts, else the last one.
    static func read(in view: NSView, until isReady: ([String]) -> Bool = { !$0.isEmpty }) async throws -> [String] {
        try await frames(in: view, until: isReady).map(\.text)
    }

    /// The same with each element's frame on the screen.
    static func frames(in view: NSView, until isReady: ([String]) -> Bool = { !$0.isEmpty }) async throws
        -> [(text: String, frame: CGRect)] {
        readers += 1
        if readers == 1 { setAssistive(true) }
        defer {
            readers -= 1
            if readers == 0 { setAssistive(false) }
        }
        var texts: [(text: String, frame: CGRect)] = []
        for _ in 0..<40 where !isReady(texts.map(\.text)) {
            try await Task.sleep(for: .milliseconds(50))
            texts = strings(in: view)
        }
        return texts
    }

    /// Presses the button VoiceOver reads as `label`; false when there is none.
    static func press(_ label: String, in view: NSView) async throws -> Bool {
        readers += 1
        if readers == 1 { setAssistive(true) }
        defer {
            readers -= 1
            if readers == 0 { setAssistive(false) }
        }
        for _ in 0..<40 {
            if press(label, under: view) { return true }
            try await Task.sleep(for: .milliseconds(50))
        }
        return false
    }

    /// A mouse click in the middle of the element VoiceOver reads as `label`.
    static func click(_ label: String, in window: NSWindow) async throws {
        let frame = try await frames(in: window.contentView!) { $0.contains(label) }.first { $0.text == label }?.frame
        let found = try #require(frame, "\(label)")
        await window.click(at: window.convertPoint(fromScreen: NSPoint(x: found.midX, y: found.midY)))
    }

    private static func press(_ label: String, under element: NSObject) -> Bool {
        func value(_ name: String) -> Any? {
            let selector = NSSelectorFromString(name)
            return element.responds(to: selector) ? element.perform(selector)?.takeUnretainedValue() : nil
        }
        let action = NSSelectorFromString("accessibilityPerformPress")
        if value("accessibilityLabel") as? String == label, element.responds(to: action) {
            typealias Press = @convention(c) (NSObject, Selector) -> Bool
            if unsafeBitCast(element.method(for: action), to: Press.self)(element, action) { return true }
        }
        return ((value("accessibilityChildren") as? [NSObject]) ?? []).contains { press(label, under: $0) }
    }

    private static var readers = 0

    /// SwiftUI builds the tree only while an assistive app asks for it.
    private static func setAssistive(_ isOn: Bool) {
        _ = NSApplication.shared.perform(NSSelectorFromString("accessibilitySetValue:forAttribute:"),
                                         with: isOn as NSNumber, with: "AXEnhancedUserInterface" as NSString)
    }

    private static func strings(in element: NSObject) -> [(text: String, frame: CGRect)] {
        func value(_ name: String) -> Any? {
            let selector = NSSelectorFromString(name)
            return element.responds(to: selector) ? element.perform(selector)?.takeUnretainedValue() : nil
        }
        let own = [value("accessibilityLabel") as? String, value("accessibilityValue") as? String].compactMap { $0 }
        let frame = (element as? any NSAccessibilityElementProtocol)?.accessibilityFrame() ?? .zero
        return own.map { ($0, frame) } + ((value("accessibilityChildren") as? [NSObject]) ?? []).flatMap(strings)
    }
}

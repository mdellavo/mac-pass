import AppKit
import ApplicationServices
import Carbon.HIToolbox
import PassCore

/// Types Auto-Type actions into another app with synthetic keyboard events. Needs the
/// Accessibility permission. Characters are sent as Unicode strings, so the keyboard layout
/// does not matter, and nothing passes through the clipboard.
///
/// Safety: before every action it checks that the target app is still frontmost, and stops if
/// you switched away, so a password is never typed into the wrong app.
@MainActor
enum AutoTyper {
    enum Failure: LocalizedError {
        case notAllowed
        case noTarget
        case targetNotFrontmost(String)

        var errorDescription: String? {
            switch self {
            case .notAllowed:
                "Pass for macOS needs Accessibility access to type. Allow it in System Settings → Privacy & Security → Accessibility, then try again."
            case .noTarget: "There’s no other app to type into. Click in the app you want to sign in to first."
            case .targetNotFrontmost(let name): "Auto-Type stopped because \(name) is no longer the frontmost app."
            }
        }
    }

    static var isAllowed: Bool { AXIsProcessTrusted() }

    /// Shows the system prompt that leads to the Accessibility pane.
    static func requestPermission() {
        // The value of kAXTrustedCheckOptionPrompt (a global var, which Swift 6 won't read here).
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    static func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    static func perform(_ actions: [AutoType.Action], into target: NSRunningApplication) async throws {
        guard isAllowed else {
            requestPermission()
            throw Failure.notAllowed
        }
        let name = target.localizedName ?? "The target app"

        // Step out of the way and bring the target forward.
        if NSApp.isActive { NSApp.hide(nil) }
        target.activate()
        guard await waitUntil(seconds: 2, { isFrontmost(target) }) else { throw Failure.targetNotFrontmost(name) }
        // Wait for the shortcut's modifier keys (⇧ in ⇧↩, say) to be released, then let focus settle.
        _ = await waitUntil(seconds: 3) { CGEventSource.flagsState(.combinedSessionState).intersection(modifierMask).isEmpty }
        try await Task.sleep(for: .milliseconds(150))

        let source = CGEventSource(stateID: .hidSystemState)
        for action in actions {
            guard isFrontmost(target) else { throw Failure.targetNotFrontmost(name) }
            switch action {
            case .type(let text):
                for character in text {
                    guard isFrontmost(target) else { throw Failure.targetNotFrontmost(name) }
                    post(character: character, source: source)
                    try await Task.sleep(for: .milliseconds(6))
                }
            case .key(let key):
                post(keyCode: keyCode(key), source: source)
                try await Task.sleep(for: .milliseconds(30))
            case .delay(let ms):
                try await Task.sleep(for: .milliseconds(ms))
            }
        }
    }

    private static let modifierMask: CGEventFlags = [.maskShift, .maskControl, .maskAlternate, .maskCommand]

    private static func isFrontmost(_ app: NSRunningApplication) -> Bool {
        NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier
    }

    private static func waitUntil(seconds: Double, _ condition: () -> Bool) async -> Bool {
        let deadline = Date.now.addingTimeInterval(seconds)
        while !condition() {
            guard Date.now < deadline else { return false }
            try? await Task.sleep(for: .milliseconds(25))
        }
        return true
    }

    private static func post(character: Character, source: CGEventSource?) {
        let units = Array(String(character).utf16)
        for keyDown in [true, false] {
            // Key code 0 with a Unicode string: apps read the string, whatever the layout.
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: keyDown) else { continue }
            event.flags = []
            units.withUnsafeBufferPointer { event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: $0.baseAddress) }
            event.post(tap: .cghidEventTap)
        }
    }

    private static func post(keyCode: CGKeyCode, source: CGEventSource?) {
        for keyDown in [true, false] {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: keyDown) else { continue }
            event.flags = []
            event.post(tap: .cghidEventTap)
        }
    }

    private static func keyCode(_ key: AutoType.Key) -> CGKeyCode {
        let code = switch key {
        case .tab: kVK_Tab
        case .enter: kVK_Return
        case .space: kVK_Space
        case .escape: kVK_Escape
        case .backspace: kVK_Delete
        case .up: kVK_UpArrow
        case .down: kVK_DownArrow
        case .left: kVK_LeftArrow
        case .right: kVK_RightArrow
        }
        return CGKeyCode(code)
    }
}

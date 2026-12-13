import AppKit
import Testing
@testable import PassCore

@MainActor
@Suite struct SecureClipboardTests {
    let pasteboard = NSPasteboard.withUniqueName()

    @Test func copyMarksConcealedAndTransient() {
        let clipboard = SecureClipboard(pasteboard: pasteboard)
        clipboard.copy("hunter2", clearAfter: nil)
        #expect(pasteboard.string(forType: .string) == "hunter2")
        let types = pasteboard.types ?? []
        #expect(types.contains(SecureClipboard.concealedType))
        #expect(types.contains(SecureClipboard.transientType))
        #expect(clipboard.ownsContents)
    }

    @Test func clearsOwnCopy() {
        let clipboard = SecureClipboard(pasteboard: pasteboard)
        var released = false
        clipboard.onRelease = { released = true }
        clipboard.copy("hunter2", clearAfter: nil)
        clipboard.clearIfOwned()
        #expect(pasteboard.string(forType: .string) == nil)
        #expect(released)
        #expect(!clipboard.ownsContents)
    }

    @Test func leavesLaterCopiesAlone() {
        let clipboard = SecureClipboard(pasteboard: pasteboard)
        clipboard.copy("hunter2", clearAfter: nil)
        pasteboard.clearContents()
        pasteboard.setString("user's own text", forType: .string)
        #expect(!clipboard.ownsContents)
        clipboard.clearIfOwned()
        #expect(pasteboard.string(forType: .string) == "user's own text")
    }

    @Test func autoClearsAfterDelay() async throws {
        let clipboard = SecureClipboard(pasteboard: pasteboard)
        clipboard.copy("hunter2", clearAfter: .milliseconds(100))
        #expect(pasteboard.string(forType: .string) == "hunter2")
        try await Task.sleep(for: .milliseconds(400))
        #expect(pasteboard.string(forType: .string) == nil)
    }

    @Test func newCopyRestartsTimer() async throws {
        let clipboard = SecureClipboard(pasteboard: pasteboard)
        clipboard.copy("first", clearAfter: .milliseconds(100))
        clipboard.copy("second", clearAfter: nil)
        try await Task.sleep(for: .milliseconds(300))
        #expect(pasteboard.string(forType: .string) == "second")
    }
}

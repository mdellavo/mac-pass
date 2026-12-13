import AppKit

/// Copies secrets to the clipboard with the protections password managers use:
///
/// - `org.nspasteboard.ConcealedType` and `TransientType` markers (nspasteboard.org), so
///   clipboard managers such as Maccy, Raycast and Alfred do not record the value.
/// - `.currentHostOnly`, so the value does not travel to other devices over Universal Clipboard.
/// - Auto-clear after a delay, only if the clipboard still holds what Pass for macOS put there.
/// - Clearing at quit.
@MainActor
public final class SecureClipboard {
    public static let concealedType = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
    public static let transientType = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")

    private let pasteboard: NSPasteboard
    /// `changeCount` right after our last write; `nil` when we own nothing.
    private var ownedChangeCount: Int?
    private var clearTask: Task<Void, Never>?

    /// Called when Pass for macOS gives up the clipboard: cleared by timer, on lock, or overwritten
    /// by another copy and then checked.
    public var onRelease: (() -> Void)?

    public init(pasteboard: NSPasteboard = .general) {
        self.pasteboard = pasteboard
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.clearIfOwned() }
        }
    }

    /// Whether the clipboard still holds the app's last copy.
    public var ownsContents: Bool {
        ownedChangeCount != nil && ownedChangeCount == pasteboard.changeCount
    }

    /// Copies `string`. With `clearAfter`, clears it after that delay unless something else
    /// has been copied since.
    public func copy(_ string: String, clearAfter: Duration?) {
        clearTask?.cancel()
        pasteboard.prepareForNewContents(with: .currentHostOnly)
        pasteboard.setString(string, forType: .string)
        pasteboard.setData(Data(), forType: Self.concealedType)
        pasteboard.setData(Data(), forType: Self.transientType)
        ownedChangeCount = pasteboard.changeCount

        if let clearAfter {
            clearTask = Task { [weak self] in
                try? await Task.sleep(for: clearAfter)
                guard !Task.isCancelled else { return }
                self?.clearIfOwned()
            }
        }
    }

    /// Clears the clipboard if it still holds the app's copy. Leaves anything copied
    /// later by the user alone.
    public func clearIfOwned() {
        clearTask?.cancel()
        clearTask = nil
        guard let owned = ownedChangeCount else { return }
        ownedChangeCount = nil
        if pasteboard.changeCount == owned { pasteboard.clearContents() }
        onRelease?()
    }
}

/// Talks to the running gpg-agent.
public enum GPGAgent {
    /// Makes gpg-agent forget cached passphrases (`gpgconf --reload gpg-agent`).
    /// This affects every program that uses GnuPG, not just Pass for macOS.
    public static func forgetPassphrases(configuration: PassConfiguration) async throws {
        guard let gpgconf = configuration.tools.gpgconf else { throw PassError.toolMissing("gpgconf") }
        let result = try await ProcessRunner.run(gpgconf, arguments: ["--reload", "gpg-agent"],
                                                 environment: configuration.processEnvironment())
        guard result.status == 0 else {
            throw PassError.commandFailed(status: result.status, message: result.stderrText)
        }
    }
}

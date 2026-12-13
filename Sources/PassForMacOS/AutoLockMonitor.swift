import AppKit
import CoreGraphics

/// Locks Pass for macOS when the screen locks, the screen saver starts, the Mac sleeps,
/// the user switches away (fast user switching), or the Mac has been idle too long.
@MainActor
final class AutoLockMonitor {
    private weak var model: AppModel?
    private var idleTimer: Timer?

    init(model: AppModel) {
        self.model = model

        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.screenDidLock() }
            }
        }

        let distributed = DistributedNotificationCenter.default()
        for name in ["com.apple.screenIsLocked", "com.apple.screensaver.didstart"] {
            distributed.addObserver(forName: .init(name), object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.screenDidLock() }
            }
        }

        idleTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkIdle() }
        }
    }

    private func screenDidLock() {
        guard UserDefaults.standard.bool(forKey: SettingsKey.lockOnScreenLock) else { return }
        lockIfNeeded(.screenLocked)
    }

    /// Uses system-wide idle time (any keyboard or mouse input), like the screen saver does.
    private func checkIdle() {
        let minutes = UserDefaults.standard.integer(forKey: SettingsKey.idleLockMinutes)
        guard minutes > 0, let anyInput = CGEventType(rawValue: ~0) else { return }
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInput)
        if idle >= TimeInterval(minutes * 60) { lockIfNeeded(.idle) }
    }

    private func lockIfNeeded(_ reason: LockReason) {
        guard let model,
              model.hasDecryptedContent || model.clipboard.ownsContents || model.contentSearch != .idle
        else { return }
        model.lock(reason)
    }
}

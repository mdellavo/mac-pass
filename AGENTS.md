# AGENTS.md

Guidance for AI coding agents working in this repository.

## What this is

MacPass is a native macOS (SwiftUI) front end for [pass](https://www.passwordstore.org/).
It **wraps the user's installed `pass` and `gpg`**: it never handles private keys or
passphrases itself. Passphrase prompts come from `gpg-agent` via `pinentry-mac`.

- Distribution: Homebrew cask, Developer ID signed and notarized. **Not** the Mac App Store,
  so the app is not sandboxed (it must reach `~/.gnupg` and `gpg-agent`).
- Version 1 is **read-only**: browse, search, show, copy. No writes to the store.

## Build and test

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer  # if xcode-select points at the Command Line Tools
swift build
swift test                 # Swift Testing; integration tests need gpg and pass installed
scripts/build-app.sh       # produces dist/MacPass.app (ad-hoc signed)
```

Run `swift test` before finishing any change. Keep the build free of warnings.

## Layout

- `Sources/PassCore`: no UI. Tool discovery (`Configuration.swift`), child processes
  (`ProcessRunner.swift`), store scanning, path safety and search (`Store.swift`), entry
  parsing (`Entry.swift`), decryptors and errors (`Decryption.swift`), setup checks
  (`Diagnostics.swift`). Put logic here so it can be tested.
- `Sources/MacPass`: SwiftUI app. `AppModel` (`@MainActor @Observable`) owns all state; the views
  read it from the environment.
- `Tests/PassCoreTests`: unit tests, plus `IntegrationTests` that create a throwaway
  `GNUPGHOME` and store under `/tmp/mpt.*` and delete them afterwards.

## Security rules (do not break these)

- **Never pass secrets as process arguments.** Use stdin and stdout pipes (`ProcessRunner`).
- **Never touch the user's real `~/.gnupg` or `~/.password-store` in tests.** Use `TestSandbox`.
- **Never log, print or persist decrypted content.** Decrypted data lives only in `AppModel.detail`
  and is dropped when the selection changes or MacPass locks (`AppModel.lock`).
- **Secrets are masked by default.** Use `SecretValue` (fields) or `maskedRaw` (raw view). Masks are a
  fixed length (`PassEntry.mask`) so they don't leak secret length. Reveals reset when the app
  resigns active (`AppModel.concealAll`).
- **Entry paths go through `StorePaths.fileURL(forEntry:in:)`**, which rejects `..`, absolute and empty paths.
- **The app never edits the user's config** (gpg-agent.conf and so on). Setup checks show a command to copy.
- **Copy through `AppModel.copy` / `SecureClipboard`**, never `NSPasteboard` directly, for anything
  from an entry. It adds the concealed and transient markers, keeps copies off Universal Clipboard,
  and auto-clears.
- **Reveal state lives in `AppModel.revealed`** (keys in `RevealKey`), not in view `@State`, so lock,
  selection change, app deactivation and the auto-hide timer can all reset it.
- **Content search never looks at the password line, sensitive fields or OTP secrets**
  (`ContentSearch.matches`). Otherwise a search could reveal which entries share a password.
  Its results hold decrypted snippets, so they are cleared on lock and on every query change.
- **Quick Access copies without displaying** (`AppModel.quickCopy`): it decrypts, copies one value
  through `copy`, and keeps nothing.
- **Leave ⌘C alone** so it still copies selected text. Entry shortcuts use ⇧⌘C and ⌥⌘C.

## Conventions

- Swift 6 language mode with strict concurrency. Types in `PassCore` are `Sendable`.
- Target macOS 14. Prefer SwiftUI; drop to AppKit only where needed (pasteboard, NSOpenPanel,
  activation policy).
- Child processes get their environment from `PassConfiguration.processEnvironment()`
  (Homebrew `PATH`, `PASSWORD_STORE_DIR`, `LC_MESSAGES=C` so stderr can be classified).
- Entry format follows pass conventions: line 1 is the password, `key: value` lines are fields,
  `otpauth://` lines are TOTP, everything else is notes.

## Roadmap

- M0 (scaffold, setup checks) and M1 (tree, decrypt, detail and raw view): done.
- M2 (SecureClipboard, Entry menu shortcuts, lock on demand, screen lock, sleep or idle, Security settings): done.
- M3 (`FuzzyMatcher` / `StoreSearch`, opt-in `ContentSearch`, FSEvents `StoreWatcher`): done.
- M4 (`MenuBarExtra`, `QuickAccessPanelController` and Carbon `GlobalHotKey`, Dock toggle, `SMAppService` login item): done.
- M5: TOTP, Large Type and QR code, favorites and recents, metadata and git status, Developer ID signing,
  notarization, Homebrew cask.
- v1.x: Auto-Type, entry history from git, field search syntax, expiry dates and tags, attachments, Touch ID.
- v2: editing, password generator, git sync, health report, ssh-agent, import.

# MacPass

A native macOS app for [pass](https://www.passwordstore.org/), the standard Unix password manager.

MacPass wraps your installed `pass` and `gpg`. Your keys stay in `~/.gnupg`, and `gpg-agent`
asks for your passphrase through `pinentry-mac`. The store files stay plain `pass` files, so
the command line keeps working alongside the app.

> **Status:** early development. Version 1 is read-only.

## Features

- Tree of folders and entries, read straight from the store folder
- Entry pane: password, labeled fields (username, URL, and so on), and notes
- Raw view (⌥⌘U) of the decrypted text exactly as stored
- Secrets masked until revealed. Masks are a fixed length and hide again when the app loses focus.
- Copy buttons for the password and each field, plus shortcuts: ⇧⌘C copies the password, ⌥⌘C the username,
  and ⇧⌘P reveals the password. Copies are hidden from clipboard managers, kept off Universal Clipboard,
  and cleared after 45 s.
- Lock (⌘L) clears decrypted contents. It also happens automatically when the screen locks, the Mac
  sleeps, or after a period of inactivity. Locking can optionally make gpg-agent forget cached passphrases.
- Menu bar panel and a global **Quick Access** shortcut (⇧⌘Space by default) that opens a search panel
  over any app: ↩ copies the password, ⌥↩ the username, ⌘↩ opens the entry in MacPass
- Can run from the menu bar only (no Dock icon), keeps running when the window is closed, and can open at login
- One-time codes (TOTP, including Steam Guard) with a countdown, read from `otpauth://` lines as written by pass-otp.
  ⌃⌘C copies the code, and a setup QR code moves the secret to another authenticator.
- Large Type (⌥⌘L) and QR code views of a password, for typing it on another device
- Favorites (⌘D) and recent entries, shown in the sidebar and in Quick Access
- Entry details: path, modified date, last git commit, and who it is encrypted for. Git branch and
  sync status appear under the sidebar (read-only; MacPass never fetches or pushes).
- Right-click actions on entries: copy password, username or one-time code without opening the entry
- Security settings: clipboard timeout, auto-hide for revealed secrets, hidden notes, lock triggers
- Fuzzy name search with matched characters in bold (`gh` finds `web/github`, `gc` finds `GoogleCloud`)
- Opt-in search inside entries: usernames, URLs, other plain fields and notes. Never passwords or secret fields.
- The tree reloads by itself when the store changes on disk (`pass insert`, `git pull`, sync tools)
- Each folder shows who its entries are encrypted to (`.gpg-id`)
- Setup check for gpg, pass, pinentry, secret keys and the store, with commands to fix problems
- Decrypts with `pass show`, or with `gpg` directly

Planned: Auto-Type, entry history from git, Touch ID and more. See [AGENTS.md](AGENTS.md#roadmap).

## Requirements

- macOS 14 or later
- `brew install gnupg pass pinentry-mac`
- `pinentry-program /opt/homebrew/bin/pinentry-mac` in `~/.gnupg/gpg-agent.conf`
  (**MacPass → Check Setup…** shows the exact command)

## Build and run

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer   # if xcode-select points at the Command Line Tools
swift test                    # unit tests plus integration tests with a throwaway GNUPGHOME
scripts/build-app.sh          # builds dist/MacPass.app
open dist/MacPass.app
```

You can also open `Package.swift` in Xcode.

## Layout

| Path | What it holds |
|---|---|
| `Sources/PassCore` | Logic with no UI: tool discovery, store scanning, decryption, entry parsing, setup checks |
| `Sources/MacPass` | SwiftUI app: sidebar tree, entry pane, raw view, setup check, settings |
| `Tests/PassCoreTests` | Swift Testing suites |
| `Support/Info.plist` | App bundle metadata |
| `scripts/build-app.sh` | Builds the `.app` bundle |

## Releasing

MacPass ships as a Developer ID–signed, notarized Homebrew cask.

1. One-time setup (needs an Apple Developer Program membership):
   - Create a *Developer ID Application* certificate.
   - Store notary credentials with `xcrun notarytool store-credentials`.
   - Create the tap repository `mdellavo/homebrew-tap`.
2. Locally: `SIGN_IDENTITY="Developer ID Application: … (TEAMID)" NOTARY_PROFILE=… scripts/release.sh 1.0.0`
   produces `dist/MacPass-1.0.0.zip` and `dist/macpass.rb`.
3. Or in CI: add the secrets listed in `.github/workflows/release.yml` and push a `v1.0.0` tag.
   The workflow tests, signs, notarizes, publishes a GitHub release and updates the tap.

Users then install with `brew install mdellavo/tap/macpass`.

## License

MacPass is free software, licensed under the [GNU General Public License v3.0](LICENSE).

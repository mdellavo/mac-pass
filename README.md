# Pass for macOS

**A native macOS app for [pass](https://www.passwordstore.org/), the standard Unix password manager.**

[![CI](https://github.com/mdellavo/pass-macos/actions/workflows/ci.yml/badge.svg)](https://github.com/mdellavo/pass-macos/actions/workflows/ci.yml)
[![License: GPL v3](https://img.shields.io/badge/License-GPLv3-blue.svg)](LICENSE)
![macOS 14+](https://img.shields.io/badge/macOS-14%2B-black)

Pass for macOS is a SwiftUI front end for your existing `pass` store. It wraps the `pass` and `gpg`
you already have installed: your keys stay in `~/.gnupg`, `gpg-agent` asks for your passphrase
through `pinentry-mac`, and the store stays plain `pass` files, so the command line, git sync
and your phone app keep working alongside it.

**Website:** https://mdellavo.github.io/pass-macos/

![Pass for macOS main window](docs/images/main.png)

> **Status:** early development. Version 1 is read-only: browse, search, view and copy.
> Editing comes in version 2. Screenshots use a demo store with made-up data.

## Features

### Browse and view
- **Store tree** read straight from the store folder, with favorites at the top and a git status line
  (branch, commits to push or pull, last change)
- **Entry view** shows the password, labeled fields (username, URL, and so on) and notes, following
  pass conventions
- **Raw view** (⌥⌘U) of the decrypted text exactly as stored, with secrets still masked
- **One-time codes** (TOTP, including Steam Guard) with a live countdown, read from `otpauth://` lines
  as written by pass-otp
- **Entry details**: path, modified date, last git commit and who the entry is encrypted for
- **Large Type** (⌥⌘L) and **QR code** views for typing a password on another device

### Find things fast
- **Fuzzy search** with matched letters in bold: `gh` finds `Work/github`, `gc` finds `GoogleCloud`
- **Search inside entries** (opt-in): usernames, URLs, other plain fields and notes. Never passwords.
- **Quick Access** (⇧⌘Space by default): a search panel over any app. ↩ copies the password,
  ⌥↩ the username, ⌃↩ the one-time code.
- **Menu bar panel** with the same search, plus favorites and recent entries

| Fuzzy search | Quick Access | Menu bar |
|:---:|:---:|:---:|
| ![Fuzzy search](docs/images/search.gif) | ![Quick Access panel](docs/images/quick-access.gif) | ![Menu bar search](docs/images/menu-bar.gif) |

### Careful with secrets
- Passwords and secret fields are **masked** with fixed-length dots until revealed, and hide again
  after 30 seconds, when you switch apps, or when you switch entries
- **Clipboard protection**: copies are marked so clipboard managers (Maccy, Raycast, Alfred) skip them,
  stay off Universal Clipboard, and are cleared after 45 seconds only if the clipboard still holds them
- **Locking** (⌘L) clears decrypted contents. It also happens on screen lock, sleep and inactivity, and
  can optionally make `gpg-agent` forget cached passphrases.
- **No secrets on disk or in arguments**: decrypted text stays in memory, passes through pipes rather
  than command-line arguments, and favorites and recents store entry names only
- **Read-only git**: Pass for macOS never fetches, pulls, pushes or commits

### More screenshots

| | |
|:---:|:---:|
| ![Raw view](docs/images/raw.png) Raw view | ![Copied to clipboard](docs/images/copied.png) Copy with auto-clear |
| ![Large Type](docs/images/large-type.png) Large Type | ![QR code](docs/images/qr-code.png) QR code |
| ![Security settings](docs/images/settings.png) Security settings | ![Setup check](docs/images/setup-check.png) Setup check |
| ![Locked](docs/images/locked.png) Locked | ![Folder details](docs/images/folder.png) Folder details |

## Install

### Homebrew (once the first release is published)

```sh
brew install mdellavo/tap/pass-macos
```

The cask installs `gnupg`, `pass` and `pinentry-mac` as dependencies.

### From source

Requirements: macOS 14 or later, Xcode 16 or later (Swift 6), and Homebrew.

```sh
brew install gnupg pass pinentry-mac
git clone https://github.com/mdellavo/pass-macos.git
cd pass-macos
scripts/build-app.sh            # builds dist/Pass for macOS.app
cp -R "dist/Pass for macOS.app" /Applications/
```

### Set up the passphrase prompt

Pass for macOS needs a graphical pinentry so GnuPG can ask for your passphrase. Add this line to
`~/.gnupg/gpg-agent.conf`, then restart the agent:

```sh
echo "pinentry-program $(brew --prefix)/bin/pinentry-mac" >> ~/.gnupg/gpg-agent.conf
gpgconf --kill gpg-agent
```

**Pass for macOS → Check Setup…** checks this and everything else the app needs (gpg, pass, your secret
keys and the store), and shows a command to copy for anything that's missing.

The app uses `$PASSWORD_STORE_DIR` or `~/.password-store`. You can choose another store in
**Settings → General**.

## Keyboard shortcuts

| Action | Shortcut |
|---|---|
| Quick Access (from any app) | ⇧⌘Space (configurable) |
| Copy password | ⇧⌘C |
| Copy username | ⌥⌘C |
| Copy one-time code | ⌃⌘C |
| Reveal or hide password | ⇧⌘P |
| Show password in Large Type | ⌥⌘L |
| Show raw contents | ⌥⌘U |
| Add to or remove from favorites | ⌘D |
| Lock | ⌘L |
| Reload store | ⌘R |
| In Quick Access: copy password, username or code, or open the entry | ↩, ⌥↩, ⌃↩, ⌘↩ |

## Roadmap

**Version 1 (read-only)**
- [x] M0: project, tool discovery, setup check
- [x] M1: store tree, decryption with `pass` or `gpg`, entry and raw views
- [x] M2: secure clipboard, shortcuts, locking, security settings
- [x] M3: fuzzy search, opt-in search inside entries, live reload when the store changes
- [x] M4: menu bar panel, Quick Access hotkey, Dock and login options
- [x] M5: one-time codes, Large Type and QR code, favorites and recents, git details, release pipeline
- [ ] First signed and notarized release on Homebrew

**Version 1.x (still read-only)**
- [ ] Auto-Type: type the username and password into the app in front
- [ ] Entry history from git, with older versions decrypted on demand
- [ ] Field search syntax (`user:`, `url:`, `tag:`, `is:expired`)
- [ ] Expiry dates and tags from `expires:` and `tags:` fields
- [ ] Previews for binary entries, such as attachments
- [ ] Touch ID before revealing

**Version 2 (editing)**
- [ ] Add, edit, move and delete entries, with a password and passphrase generator
- [ ] Git pull and push
- [ ] Health report: weak, reused and old passwords, plus an opt-in check against Have I Been Pwned
- [ ] Add SSH keys to `ssh-agent`; import from other password managers

**Version 3**
- [ ] macOS AutoFill extension for Safari and other apps

## Development

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer   # if xcode-select points at the Command Line Tools
swift test                      # unit tests plus integration tests with a throwaway GNUPGHOME
scripts/build-app.sh            # dist/Pass for macOS.app (UNIVERSAL=1 for arm64 + x86_64)
scripts/capture-screenshots.sh  # regenerate docs/images from a demo store with made-up data
```

| Path | What it holds |
|---|---|
| `Sources/PassCore` | Logic with no UI: tools, processes, store scanning, search, parsing, TOTP, git, clipboard |
| `Sources/PassForMacOS` | The SwiftUI app |
| `Tests/PassCoreTests` | Swift Testing suites |
| `scripts/` | Build, release, demo store and screenshot scripts |
| `docs/` | GitHub Pages site and images |
| `packaging/` | Homebrew cask template |

See [AGENTS.md](AGENTS.md) for architecture notes and the security rules contributions must follow.

### Releasing

Pass for macOS ships as a Developer ID–signed, notarized Homebrew cask.

1. One-time setup (needs an Apple Developer Program membership): create a *Developer ID Application*
   certificate, store notary credentials with `xcrun notarytool store-credentials`, and create the
   `mdellavo/homebrew-tap` repository.
2. Locally: `SIGN_IDENTITY="Developer ID Application: … (TEAMID)" NOTARY_PROFILE=… scripts/release.sh 1.0.0`
   produces `dist/pass-macos-1.0.0.zip` and `dist/pass-macos.rb`.
3. Or in CI: add the secrets listed in `.github/workflows/release.yml` and push a `v1.0.0` tag.

## License

Pass for macOS is free software, licensed under the [GNU General Public License v3.0](LICENSE).

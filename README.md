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

> **Status:** early development. You can browse, search, view, copy and type entries, add and edit
> them with a password and passphrase generator, organize the store (rename, move, delete, new
> folders) and sync it with git. Screenshots use a demo store with made-up data.

## Features

### Browse and view
- **Store tree** read straight from the store folder, with favorites at the top and a git status line
  (branch, commits to push or pull, last change)
- **Entry view** shows the password, labeled fields (username, URL, and so on) and notes, following
  pass conventions
- **Raw view** (⌥⌘U) of the decrypted text exactly as stored, with secrets still masked
- **One-time codes** (TOTP, including Steam Guard) with a live countdown, read from `otpauth://` lines
  as written by pass-otp
- **Tags and expiry dates** from `tags:` and `expires:` fields (card dates such as `08/27` too), with a
  warning when an entry has expired or expires within 30 days
- **Field types**: `email:` opens Mail, `phone:` (and `mobile:`, `tel:`…) calls with FaceTime or your
  iPhone, `street address:` (and `address:` when it isn't a website) opens in Maps, and secret numbers
  written in groups, like `card number: 4111 1111 1111 1111`, can be copied without the spaces
- **Entry history** (⇧⌘H) from the store's git log, following renames. Pick a version to decrypt it
  and see which fields changed since, by name. **Restore This Version** saves it back with `pass insert`
  (re-encrypted for the folder's current keys and committed), so the version it replaces stays in history.
- **Previews for binary entries**: images and PDFs stored with `pass insert -m < file`, shown from
  memory behind a reveal button
- **Entry details**: path, modified date, last git commit and who the entry is encrypted for
- **Add and edit entries** (⌘N, ⌘E): the password, plus every other line exactly as written (fields,
  `otpauth://` lines, notes). Saved with `pass insert`, so it's encrypted for the folder's keys and
  committed. Saving refuses to overwrite a change made elsewhere since you opened the entry.
- **Templates** for new entries: Login, Credit Card, Bank Account, Identity, Secure Note, Wi-Fi, Server,
  Database, API Credential and Software License. They fill in `key:` lines (card numbers, CVVs and PINs
  are masked) and save as plain pass entries; fields left empty are dropped.
- **Replace Password** (Entry menu, or the password's ⋯ menu): a new password from your generator
  settings, with every other line kept exactly, like `pass generate --in-place`
- **Password and passphrase generator** (⌥⌘G, or Generate… in the editor): random characters, or random
  words from the [EFF Large Wordlist](https://www.eff.org/dice) (6 words ≈ 77 bits), with the strength in bits
- **Organize the store**: rename, duplicate (`pass cp`), move (or drag and drop) and delete entries and
  folders, and create folders, from the context menu, the File menu or the toolbar
- **Recently Deleted** at the bottom of the tree: entries deleted with git (`pass rm`, here or anywhere
  else), newest first. Select one to see when it was deleted, decrypt its last version (masked until
  revealed), or Restore it, which re-encrypts it for the folder's current keys and commits. Drop an
  entry on it to delete it.
- **Delete Permanently** (in Recently Deleted): erases an entry from the store's git history, including
  names it had before a `pass mv`, then force pushes with a lease (only if nobody pushed since). It
  shows exactly what will change, asks you to type the entry's name and for Touch ID, and refuses while
  there are uncommitted changes or commits to pull. Only the current branch is rewritten: if another
  branch, tag or stash holds the entry, it says so and stops. Backups and other clones keep their copies.
- **Git sync**: one Sync step (⌃⌘K, or click the sync button under the tree) pulls, then pushes; it only
  fast-forwards and stops before pushing if both sides changed. Turn on **Sync when Pass for macOS
  opens** in Settings to do it at every launch, in the background, and **Push after each change** to do
  it a moment after you save, rename, move, duplicate, delete or restore an entry. **Incoming and Outgoing Changes**
  (⇧⌃⌘K, or click the branch under the tree) fetches and lists the commits to pull and to push, with the
  entries each one adds, changes, renames or deletes, by name only. Commit, fetch, pull and push are there too,
  in the Git menu and the button's menu, with
  marks in the tree for entries that are new, changed, not pushed or in conflict
- **Who can read a folder**: Change… next to "Encrypted for" (or Who Can Read… in the tree's context
  menu) lists the keys in your keyring. Tick the people who should read that folder, or the whole
  store, and pass re-encrypts its entries (`pass init -p`) and commits, with a progress bar. It warns
  before you leave out your own key, and about keys gpg won't use until you've signed them.
- **Several stores**, for example personal and team: switch from the menu above the tree or with
  File ▸ Switch Store (⌃⌘1 to ⌃⌘9). Each keeps its own favorites and recents. Add, rename, reorder
  and remove them in Settings ▸ General; removing only takes a store off the list.
- **Live updates** when other tools change the store (`pass`, Finder, `git pull`, a sync app). Renamed
  or moved entries and folders keep their selection, favorite and expanded state; an open entry that
  changes on disk offers to reload; Refresh (⌘R) rescans everything
- **Large Type** (⌥⌘L) and **QR code** views for typing a password on another device
- **Health report** (Window ▸ Health Report): weak, reused, old (by git history) and expired passwords,
  popular sites that offer one-time codes you haven't set up, and plain `http://` addresses. Click a
  finding to open the entry.
- **Breach check** (opt-in, in the health report): compares passwords with
  [Have I Been Pwned](https://haveibeenpwned.com/Passwords). Online, it sends only the first 5
  characters of each password's SHA-1 hash, with padded responses. Offline, it searches a downloaded
  Pwned Passwords file on your Mac with no network access.
- **Site icons** (opt-in, in Settings): each site's own icon in the tree, fetched from the site over
  https without cookies and cached outside the store

### Find things fast
- **Fuzzy search** with matched letters in bold: `gh` finds `Work/github`, `gc` finds `GoogleCloud`
- **Search inside entries** (opt-in): usernames, URLs, other plain fields and notes. Never passwords.
- **Filters**: `user:alex`, `url:github`, `tag:finance`, `folder:work`, `is:expired`, `is:expiring`,
  `is:otp`, any other field name (`account:"main card"`), and `-` to exclude
- **Quick Access** (⇧⌘Space by default): a search panel over any app. ↩ copies the password,
  ⌥↩ the username, ⌃↩ the one-time code.
- **Menu bar panel** with the same search, plus favorites and recent entries
- **Auto-Type** (⇧⌘V, or ⇧↩ in Quick Access): types the username, Tab, password and Return into the
  app you were using. Sequences such as `{USERNAME}{ENTER}{DELAY 500}{PASSWORD}{ENTER}` can be set
  per entry in an `autotype:` field.

| Fuzzy search | Quick Access | Menu bar |
|:---:|:---:|:---:|
| ![Fuzzy search](docs/images/search.gif) | ![Quick Access panel](docs/images/quick-access.gif) | ![Menu bar search](docs/images/menu-bar.gif) |

### Careful with secrets
- Passwords and secret fields are **masked** with fixed-length dots until revealed, and hide again
  after 30 seconds, when you switch apps, or when you switch entries
- **Clipboard protection**: copies are marked so clipboard managers (Maccy, Raycast, Alfred) skip them,
  stay off Universal Clipboard, and are cleared after 45 seconds only if the clipboard still holds them
- **Unlock with Touch ID**: the app starts locked and locks again on ⌘L, screen lock, sleep and
  inactivity. Nothing decrypts (window, Quick Access, Auto-Type or search) until you unlock with Touch ID
  or your login password, even while gpg-agent still has your passphrase cached.
- **Touch ID** (optional) also before showing secrets, and before copying or typing them
- **Locking** clears decrypted contents, and can optionally make `gpg-agent` forget cached passphrases
- **Hidden from screenshots and screen sharing**: windows are marked so screen capture and sharing
  leave them out (on by default). Some capture tools may ignore this, so treat it as a safeguard.
- **No secrets on disk or in arguments**: decrypted text stays in memory, passes through pipes rather
  than command-line arguments, and favorites and recents store entry names only
- **Changes go through pass**: renames, moves and deletes run `pass mv` and `pass rm`, so entries are
  re-encrypted for their new folder's keys and every change is committed. Without git, deletes go to
  the Trash. Pulls only fast-forward, so the store is never left mid-merge.

### More screenshots

| | |
|:---:|:---:|
| ![Raw view](docs/images/raw.png) Raw view | ![Copied to clipboard](docs/images/copied.png) Copy with auto-clear |
| ![Large Type](docs/images/large-type.png) Large Type | ![QR code](docs/images/qr-code.png) QR code |
| ![Security settings](docs/images/settings.png) Security settings | ![Setup check](docs/images/setup-check.png) Setup check |
| ![Entry history](docs/images/history.png) Entry history | ![Search filters](docs/images/search-filters.png) Search filters |
| ![Expired password](docs/images/expired.png) Expiry warning | ![Image preview](docs/images/attachment.png) Binary entry preview |
| ![Locked](docs/images/locked.png) Locked | ![Folder details](docs/images/folder.png) Folder details |
| ![Entry editor](docs/images/editor.png) Entry editor | ![Password generator](docs/images/generator.png) Password generator |
| ![Recently Deleted](docs/images/trash.png) Recently Deleted | ![Delete permanently](docs/images/delete-permanently.png) Delete permanently |
| ![Health report](docs/images/health.png) Health report | ![New entry from a template](docs/images/new-entry.png) New entry from a template |
| ![Field types](docs/images/field-types.png) Card, phone and address fields | |

## Install

### Homebrew

```sh
brew tap mdellavo/tap
brew trust --cask mdellavo/tap/pass-macos   # Homebrew asks you to trust casks from third-party taps
brew install --cask mdellavo/tap/pass-macos
```

The cask installs `gnupg`, `pass` and `pinentry-mac` as dependencies.

**First launch:** releases are not yet signed with an Apple Developer ID, so macOS blocks the app
the first time. Open it once, then go to **System Settings → Privacy & Security** and click
**Open Anyway**. macOS treats each upgrade as a new app, so if you use Auto-Type, allow it again
under **Privacy & Security → Accessibility** after upgrading. Signed and notarized releases will
remove both steps.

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

The app uses `$PASSWORD_STORE_DIR` or `~/.password-store`. To use other stores too, add them with
**File → Switch Store → Add Existing Store…**, or in **Settings → General**.

### No store yet?

**Pass for macOS → Create or Clone a Store…** (also offered when no store is found) sets one up:

- **Create a New Store** runs `pass init` for the keys you tick (any secret key in your keyring that
  can encrypt) and, unless you turn it off, `pass git init` so every change is committed.
- **Clone from Git** runs `git clone` from an SSH or https address, or a folder on this Mac. Git can't
  ask for a password here, so load your SSH key into ssh-agent or the keychain, or use a credential
  helper. You need one of the secret keys the store is encrypted for to read it.

Either way, the app switches to the new store; any other store stays where it was.

## Entry format

Entries are ordinary `pass` files. Pass for macOS reads these conventions:

```
gH7!qLm2-vXr9#Tz                     ← line 1: the password
username: alex-dev                   ← fields (user, email, url, … are recognised)
url: https://github.com/login
tags: work, code                     ← tags (comma or space separated)
expires: 2027-08-31                  ← expiry date (also 2027-08 or ISO 8601)
autotype: {USERNAME}{TAB}{PASSWORD}{ENTER}
otpauth://totp/GitHub:alex-dev?secret=…&issuer=GitHub
Anything else is notes.
```

Fields whose names suggest a secret (`pin`, `token`, `api key`, `security answer`, …) are masked like
the password and are never searched.

## Keyboard shortcuts

| Action | Shortcut |
|---|---|
| Quick Access (from any app) | ⇧⌘Space (configurable) |
| Copy password | ⇧⌘C |
| Copy username | ⌥⌘C |
| Copy one-time code | ⌃⌘C |
| Auto-Type into the previous app | ⇧⌘V |
| Show entry history | ⇧⌘H |
| Reveal or hide password | ⇧⌘P |
| Show password in Large Type | ⌥⌘L |
| Show raw contents | ⌥⌘U |
| Add to or remove from favorites | ⌘D |
| Lock, or unlock with Touch ID | ⌘L |
| Refresh (rescan store, git details, changed entry) | ⌘R |
| New entry, edit entry | ⌘N, ⌘E |
| Generate a password | ⌥⌘G |
| New folder | ⇧⌘N |
| Delete the selected entry or folder | Delete (in the tree) |
| Commit changes | ⌘K |
| Sync (pull, then push) | ⌃⌘K |
| Pull, push | ⌥⌘K, ⇧⌘K |
| Incoming and outgoing changes | ⇧⌃⌘K |
| Switch to store 1 to 9 | ⌃⌘1 … ⌃⌘9 |
| In Quick Access: copy password, username or code, Auto-Type, or open the entry | ↩, ⌥↩, ⌃↩, ⇧↩, ⌘↩ |

## Roadmap

**Version 1 (read-only)**
- [x] M0: project, tool discovery, setup check
- [x] M1: store tree, decryption with `pass` or `gpg`, entry and raw views
- [x] M2: secure clipboard, shortcuts, locking, security settings
- [x] M3: fuzzy search, opt-in search inside entries, live reload when the store changes
- [x] M4: menu bar panel, Quick Access hotkey, Dock and login options
- [x] M5: one-time codes, Large Type and QR code, favorites and recents, git details, release pipeline
- [x] First release on Homebrew (unsigned, from the personal tap)
- [ ] Developer ID signing and notarization

**Version 1.x (still read-only)**
- [x] Auto-Type: type the username and password into the app you were using
- [x] Entry history from git, with older versions decrypted on demand
- [x] Field search syntax (`user:`, `url:`, `tag:`, `folder:`, `is:expired`)
- [x] Expiry dates and tags from `expires:` and `tags:` fields
- [x] Previews for binary entries, such as images and PDFs
- [x] Touch ID before revealing

**Version 2 (editing)**
- [x] Rename, move (with drag and drop) and delete entries and folders; new folders
- [x] Git commit, fetch, pull and push, with git status in the tree
- [x] Add and edit entries, with a password and passphrase generator
- [x] Health report: weak, reused and old passwords, plus an opt-in check against Have I Been Pwned
- [ ] Add SSH keys to `ssh-agent`; import from other password managers

**Version 3**
- [ ] macOS AutoFill extension for Safari and other apps ([plan](docs/autofill-plan.md))

What changed in each version is in [CHANGELOG.md](CHANGELOG.md). The full list of planned features, including pass features not exposed yet, more git features, and ideas
from 1Password and KeePassXC, is in [TODO.md](TODO.md).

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

Pass for macOS ships as a Homebrew cask in the `mdellavo/homebrew-tap` repository.

- **Unsigned (current):** `scripts/release.sh 0.1.0` builds a universal, ad-hoc signed app and writes
  `dist/pass-macos-0.1.0.zip` and `dist/pass-macos.rb`, whose caveats explain Open Anyway. In CI, push a
  `v0.1.0` tag; with a `TAP_TOKEN` secret the workflow also updates the tap.
- **Signed and notarized (later):** with an Apple Developer Program membership, create a *Developer ID
  Application* certificate and notary credentials, then run
  `SIGN_IDENTITY="Developer ID Application: … (TEAMID)" NOTARY_PROFILE=… scripts/release.sh 1.0.0`, or add the
  secrets listed in `.github/workflows/release.yml`. The same script and workflow switch to signing
  automatically, and the cask drops the unsigned note.

## License

Pass for macOS is free software, licensed under the [GNU General Public License v3.0](LICENSE).

The passphrase generator uses [EFF's Long Wordlist](https://www.eff.org/dice) by the Electronic Frontier
Foundation, licensed under [CC BY 3.0 US](https://creativecommons.org/licenses/by/3.0/us/). The dice numbers
were removed; the words are unchanged (`Sources/PassCore/Wordlist.swift`).

# Changelog

All notable changes to Pass for macOS. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and versions follow [Semantic Versioning](https://semver.org/). Install or upgrade with
`brew upgrade --cask pass-macos`.

## [Unreleased]

## [0.6.0] - 2026-12-15

### Added
- **Warnings before a key expires**: when a key the store encrypts for (yours or a teammate's) has
  expired or expires within 30 days, a line under the tree says so, and the setup check explains
  what stops working and gives the `gpg --quick-set-expire` command for your own keys. The health
  report lists them too. Only the keyring is read: nothing is decrypted.
- Saving for a key gpg won't use (expired, revoked or missing) now says which key and what to do,
  instead of gpg's last line.

## [0.5.0] - 2026-12-15

### Added
- **Import a Key…** in Who Can Read and Replace a Key: import a teammate's public key from a file,
  pasted text, or their mail domain (Web Key Directory, over https; no key servers). You see the
  keys and their fingerprints before anything is imported, and confirm you checked the fingerprint
  with its owner. Secret keys are refused. The app never signs or trusts the key for you.
- **Encrypted for other keys** in the health report: entries not encrypted for exactly the keys in
  their folder's `.gpg-id` (copied in by hand, or added on another Mac after a change), found
  without decrypting. A Re-encrypt button per folder fixes them with `pass init -p`.
- **Replace a Key…** (Pass for macOS menu, or the tree's context menu at the top level): swap one key
  for another in every `.gpg-id` that names it, for example when you or a teammate move to a new key.
  Shows the folders first, asks for Touch ID once, re-encrypts them one by one with progress, and
  if one fails, stops there and says which folders are done.
- **Create a key while setting up a store** (Create a Key… in Set Up a Password Store): enter a name,
  an email and an expiry (2 years by default), and gpg creates the key with its default algorithms.
  gpg asks for the passphrase in its own pinentry window, so the app never sees it. Then the key is
  chosen for the new store, and the sheet says where gpg saved the revocation certificate and how
  to back up the key.
- **Sync at launch** (Settings ▸ Stores, off by default): pulls, then pushes, in the
  background when the app opens. If it fails (offline, or both sides changed), a line under the
  tree says so instead of an alert.
- **Who Can Read** a folder or the whole store (Change… next to "Encrypted for", or the tree's context
  menu): tick keys from your keyring, and pass re-encrypts every entry there (`pass init -p`) and
  commits, with a progress bar. Warns before you leave out all of your own keys, about keys gpg won't
  encrypt to until you trust them, and about keys missing from your keyring. Asks for Touch ID first.
- **Several stores**: a switcher above the tree and File ▸ Switch Store (⌃⌘1 to ⌃⌘9), with a list
  in Settings ▸ Stores to add, rename, reorder and remove stores (removing never touches the
  folder). Each store keeps its own favorites and recents. Switching drops everything decrypted
  from the other store.
- **Create or clone a store** (Pass for macOS menu, Settings, the setup check, or the empty sidebar):
  create one with `pass init` for keys you pick from your keyring, tracked with `pass git init`, or
  clone one with `git clone`. Then the app switches to it. Remote addresses holding a password are
  refused; use an SSH key or a credential helper.
- **Field types in the viewer**: email fields open Mail, phone fields have a Call button, address
  fields open in Maps, and secret numbers written in groups (card and account numbers) have a second
  copy button that leaves out the spaces. Card expiry dates (`08/27`, `08/2027`) count as expiry
  dates, so expired cards get the warning.
- **Push after each change** (Settings ▸ Stores, off by default): a moment after a save,
  rename, move, duplicate, delete, restore or commit made in the app, pulls (fast-forward only), then
  pushes, once for a burst of changes. A failure shows as a line under the tree, not an alert.
- **Incoming and Outgoing Changes** (Git menu, ⇧⌃⌘K, or click the branch under the tree): fetches,
  then lists the commits to pull and to push, with the entries each one adds, changes, renames or
  deletes. Names and commit details only: nothing is decrypted.
- **Restore an earlier version** from an entry's history: Restore This Version saves it again with
  pass, encrypted for the folder's current keys, and commits. The version it replaces stays in history.

### Changed
- **Settings in six short tabs** instead of two long ones: General (app, Quick Access), Stores (the
  store list, git sync), Security (unlocking, locking, screen capture), Privacy (clipboard, showing
  secrets, recents, and everything that uses the network, now including the breach check), Auto-Type,
  and Advanced (how entries are decrypted, where gpg, pass and git were found, with Check Setup and a
  folder picker). Explanations are shorter and left-aligned, the recents count shows with Clear, and
  store names no longer show a stray "Name" label.
- The expiry banner says "This entry has expired" rather than "This password has expired", since
  the date can belong to a card or a key.
- An `address:` field that isn't a website is now an address, not a URL.
- Settings ▸ Stores lists your stores instead of a single store location. Favorites and recents
  you had stay with the store you were using.

## [0.4.1] - 2026-12-14

### Fixed
Security, from a review of the whole app:
- A save, or Replace Password, that finished after the app locked showed the entry again (and
  Replace Password copied the new password), without asking for Touch ID. It now stays locked.
- Screen lock, sleep and idle lock now also clear the entry editor, Large Type and QR codes, a
  decrypted old or deleted version, and generated passwords, not only the open entry.
- A Touch ID prompt that was open when the app locked no longer opens the editor or copies
  anything once it is answered, and doesn't start a grace period.
- Site icons are fetched only from the site itself: icon links and redirects to other hosts or to
  local addresses (including 0.0.0.0, 100.64.0.0/10 and IPv6) are ignored.
- `pwd:`, `pw:`, `passwd:` and `pword:` fields are masked and left out of content search.

Other fixes from that review:
- Entries and folders whose names start with `-` can be saved, renamed, copied and deleted.
- If a rename that only changes capitals fails halfway, the entry goes back to its old name
  instead of disappearing from the tree.
- Dragging a folder together with something inside it moves the folder once, without an error,
  and a failed move no longer skips the remaining items.
- Delete Permanently refuses when another entry used one of the same names at another time,
  instead of erasing that entry's history too.
- Delete Permanently works when the store is a folder inside a larger git repository.

Delete Permanently, from a code review:
- It could erase a different entry's history: the entry it was copied from with `pass cp`. It now
  follows only `pass mv` renames, never copies.
- It no longer deletes your git stashes. Only the rewritten branch's history log is cleared.
- It fetches before checking, and checks the branch and the remote again right before rewriting.
  Before, if someone had pushed since the last fetch, the store could end up stuck in a state no
  pull or push could fix.
- Only the current branch is rewritten. If another branch, tag, remote branch or stash also holds
  the entry, it says where and stops, instead of reporting success while copies remain. Other
  branches and tags keep their commit IDs, so fetching no longer fails with "would clobber
  existing tag" afterwards.
- If cleaning up fails after the rewrite, the force push is still offered, and the tree is
  refreshed.
- A pending force push no longer carries over to a different store.

## [0.4.0] - 2026-12-14

### Added
- **Recently Deleted** at the bottom of the tree: entries deleted with git (`pass rm`, from the app or
  anywhere else), newest first. See when one was deleted, decrypt its last version (masked until
  revealed), or **Restore** it, re-encrypted for the folder's current keys and committed. Drop an entry
  on it to delete it.
- **Delete Permanently** from Recently Deleted: erases an entry from the store's git history, including
  names it had before a `pass mv`, then force pushes with a lease (only if nobody pushed since). It shows
  exactly what will change, asks you to type the entry's name and for Touch ID, and refuses while there
  are uncommitted changes or commits to pull.
- **Sync** (Git ▸ Sync, ⌃⌘K, or clicking the sync button under the tree): pulls, then pushes, in one
  step. It only fast-forwards, and stops before pushing if both sides changed.
- **Duplicate** entries and folders with `pass cp`.
- **Replace Password**: a new password from your generator settings, keeping every other line, like
  `pass generate --in-place`.
- **Templates** for new entries: Login, Credit Card, Bank Account, Identity, Secure Note, Wi-Fi, Server,
  Database, API Credential and Software License. Empty template fields are dropped on save.
- An **app icon**. The app had none, so macOS showed the generic icon.

### Changed
- Notes show in a fixed-width font in the fields view.
- `card number`, `account number`, `iban`, `ssn` and `tax id` fields are masked as secrets.

## [0.3.0] - 2026-12-13

### Added
- **Unlock with Touch ID** (on by default): the app starts locked and locks again on ⌘L, screen lock,
  sleep and inactivity. Nothing decrypts until you unlock with Touch ID or your login password.
- **Add and edit entries** (⌘N, ⌘E), saved with `pass insert`. Everything after the password line is
  kept exactly as written, and saving refuses to overwrite a change made elsewhere.
- **Password and passphrase generator** (⌥⌘G). Passphrases use the
  [EFF Large Wordlist](https://www.eff.org/dice) (6 words ≈ 77 bits).
- **Health report** (Window ▸ Health Report): weak, reused, old and expired passwords, sites that offer
  one-time codes you haven't set up, and plain `http://` addresses.
- **Breach check** (opt-in): Have I Been Pwned, sending only the first 5 characters of each password's
  SHA-1 hash, or an offline Pwned Passwords file.
- **Site icons** (opt-in), fetched from each site itself over https.
- **Hidden from screenshots and screen sharing** (on by default).

### Fixed
- The tree now redraws after renames, moves and pulls; folders could show stale contents.

## [0.2.0] - 2026-12-13

### Added
- **Organize the store**: rename, move (with drag and drop) and delete entries and folders, and create
  folders, through `pass mv` and `pass rm`. Without git, deletes go to the Trash.
- **Git**: commit, fetch, pull (fast-forward only) and push, with marks in the tree for entries that are
  new, changed, not pushed or in conflict.
- The app follows changes made by other tools, including renames and moves, keeping the selection,
  favorites and expanded folders. Refresh (⌘R) rescans everything.

## [0.1.0] - 2026-12-13

First release, read-only.

### Added
- Store tree with favorites and recents; entry, fields and raw views; binary entry previews.
- Secure clipboard (concealed, kept off Universal Clipboard, cleared automatically), masked secrets,
  locking, and optional Touch ID before showing or copying secrets.
- Fuzzy search, opt-in search inside entries, and filters (`user:`, `url:`, `tag:`, `folder:`,
  `is:expired` and more).
- Menu bar panel, Quick Access hotkey, Dock and login options.
- One-time codes (TOTP), Large Type and QR codes, tags and expiry dates.
- Entry history from git, and Auto-Type into the app you were using.
- Setup check for gpg, pass, pinentry-mac, keys and the store.

[Unreleased]: https://github.com/mdellavo/pass-macos/compare/v0.6.0...HEAD
[0.6.0]: https://github.com/mdellavo/pass-macos/compare/v0.5.0...v0.6.0
[0.5.0]: https://github.com/mdellavo/pass-macos/compare/v0.4.1...v0.5.0
[0.4.1]: https://github.com/mdellavo/pass-macos/compare/v0.4.0...v0.4.1
[0.4.0]: https://github.com/mdellavo/pass-macos/compare/v0.3.0...v0.4.0
[0.3.0]: https://github.com/mdellavo/pass-macos/compare/v0.2.0...v0.3.0
[0.2.0]: https://github.com/mdellavo/pass-macos/compare/v0.1.0...v0.2.0
[0.1.0]: https://github.com/mdellavo/pass-macos/releases/tag/v0.1.0

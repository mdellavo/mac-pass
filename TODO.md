# TODO

Features still to build, from four sources:

1. **pass itself**: commands, options and extensions the app doesn't use yet, and the gpg setup under it.
2. **Git**: more of the store's git history and sync, beyond commit, fetch, pull and push.
3. **1Password** and **KeePassXC**: features those apps have that would fit a pass front end.
4. **Housekeeping**: distribution, quality and polish.

Each item notes how it maps to pass and any security catch. Priorities:

- **Next**: clear value, fits the design, reasonable effort.
- **Later**: worth doing, but bigger or less urgent.
- **Maybe**: needs a decision first.
- **Won't do**: conflicts with how pass works, or with the app's security rules (see `AGENTS.md`).

Already done, so not listed: browsing, fuzzy and field search, masked fields, secure clipboard, Touch ID
unlock, auto-lock, Quick Access, menu bar, Auto-Type, one-time codes, QR codes, Large Type, tags,
expiry, favorites, recents, history from git, binary previews, add and edit, password and passphrase
generator, rename, move, delete, new folders, git commit, fetch, pull and push, and git marks in the tree.
Items ticked below shipped since this list was first written; `CHANGELOG.md` says in which version.

---

## 1. pass features not exposed yet

### Commands and options

- [x] **Duplicate an entry** (`pass cp`). Add "Duplicate…" to the context menu, as a template for
      similar accounts. It goes through pass, so it re-encrypts for the destination's keys and commits.
- [x] **Replace the password, keep the rest** (`pass generate --in-place`). Add a "Generate New
      Password" action on an entry that keeps its fields and notes. The app already does this through
      the editor; this makes it one click. Use the app's own generator and `pass insert`, so the value
      never appears in arguments.
- [ ] **Next: Respect pass's generator defaults.** Pre-fill the generator from
      `PASSWORD_STORE_GENERATED_LENGTH`, `PASSWORD_STORE_CHARACTER_SET` and
      `…_CHARACTER_SET_NO_SYMBOLS`. Apps opened from Finder don't see shell variables, so read them from
      a shell once (`zsh -lic env`), or offer the same options in Settings.
- [ ] **Next: Respect `PASSWORD_STORE_CLIP_TIME`** as the default clipboard-clear time, for the same
      reason.
- [x] **Manage who an entry is encrypted for** (`pass init [-p subfolder] gpg-id…`).
  - Show and edit a folder's `.gpg-id`: add or remove recipients, picking from `gpg --list-keys`.
  - pass then re-encrypts the folder.
  - Warn before removing your own key.
  - Show a progress bar, since this decrypts and re-encrypts every entry.
- [ ] **Later: Check signed `.gpg-id` files** (`PASSWORD_STORE_SIGNING_KEY`).
  - Check `.gpg-id.sig` and warn if the signature is missing or invalid. A tampered `.gpg-id` can add
    an attacker's key to future encryptions.
  - Offer to sign after editing recipients.
- [x] **Create a new store** (`pass init`) or **clone one from a git remote** (`git clone` into
      `PASSWORD_STORE_DIR`), from the setup screen. Today a new user must do this in Terminal first.
- [ ] **Later: Set up a git remote and push for the first time** (`pass git remote add`,
      `push -u`). Today "no upstream" sends you to Terminal.
- [x] **Several stores** (more than one `PASSWORD_STORE_DIR`). Add a store switcher in the sidebar,
      with favorites and settings per store. People often keep separate work and personal stores, or a
      shared team store. Favorites and recents are per store; other settings are shared.
- [ ] **Maybe: Show every store at once** in Quick Access and search, rather than only the current one.
      Each result would need its store, and copying from another store must not switch the window.
- [ ] **Maybe: Search inside entries with pass's grep** (`pass grep`). The app's own search inside
      entries already covers this, and skips secret fields, which `pass grep` doesn't. Only worth doing
      for `grep`'s full regex syntax.
- [ ] **Maybe: Alternative keys** (`PASSWORD_STORE_KEY`, `PASSWORD_STORE_GPG_OPTS`). Pass them through
      for people who use them (smartcards, a specific subkey). Check that the setup check explains
      them.
- [ ] **Maybe: Copy any line by number** (`pass show -c N`). Copying a field covers almost all of this.

### Keys and gpg

The app never handles private keys or passphrases: pinentry asks for them, and the app never edits the
user's config or keyring trust. These items read gpg's state, or run gpg so that gpg does the asking.

- [ ] **Next: Warn before your key expires.** A setup check and a health report line for secret keys
      and encryption subkeys that expire within 30 days or have already expired.
  - Read the expiry from `gpg --list-secret-keys --with-colons` (field 7), which `Diagnostics` already
    runs.
  - An expired encryption subkey makes `pass insert` fail with an unclear error. Classify that error
    too, and point to `gpg --quick-set-expire` as a command to copy.
- [ ] **Next: Detect two gpg installs.** GPG Suite and Homebrew gpg installed together mean two agents,
      sockets that don't match, and the wrong pinentry.
  - Add a setup check that finds both and compares `gpgconf --list-dirs agent-socket` for each one.
  - Explain which one the app uses (`PassConfiguration`), with a command to copy. Never fix it for the
    user.
- [ ] **Later: Find entries encrypted for the wrong keys.** Compare each entry's recipients with its
      folder's `.gpg-id`.
  - Read the recipients with `gpg --list-packets --batch` (or `--list-only`) on the ciphertext. That
    reads packet headers only, so it never decrypts or prompts.
  - Catches entries added on another machine after a recipient change, files copied in by hand, and
    entries no key on this Mac can open.
  - Show it in the health report, with "Re-encrypt this folder" as the fix (`pass init -p`, the same
    path as the recipients sheet).
  - Recipients are key IDs, not secrets, but list entry names only, as the rest of the report does.
- [ ] **Later: Import a public key** in the recipients sheet, from a file, the clipboard or WKD
      (`gpg --locate-keys`).
  - Show the fingerprint, and ask the user to check it out of band before adding it.
  - The app doesn't sign or trust the key. If gpg refuses to encrypt to an untrusted key, show the
    `--lsign-key` command to copy (see Won't do).
- [ ] **Later: Rotate a key across the store.** Replace an old key ID with a new one in every
      `.gpg-id` that lists it, then re-encrypt each folder with `pass init -p`. Show the folders first,
      then progress per folder. Stop at the first failure and say which folders are done.
- [ ] **Later: Create a key during store setup** (`gpg --quick-generate-key`, or `--full-generate-key`
      for choices). gpg asks for the passphrase through pinentry, never the app. Then use the new
      fingerprint for `pass init`. Suggest an expiry date, and mention the revocation certificate gpg
      writes to `openpgp-revocs.d`.
- [ ] **Won't do: Export or back up secret keys.** The app never handles private keys. Documentation
      can point to `gpg --export-secret-keys` and paperkey instead.
- [ ] **Won't do: Sign or trust keys for the user** (`--lsign-key`, `--edit-key trust`). It changes the
      keyring's trust model. Show the command to copy instead, as the app does for config.

### Extensions (`.extensions`, `PASSWORD_STORE_ENABLE_EXTENSIONS`)

- [ ] **Next: Add a one-time code from a QR code** (the job of pass-otp's `otp insert` and `otp append`).
  - Take the QR code from a screenshot, an image file or the clipboard, and read it with Vision on the
    Mac.
  - Validate the `otpauth://` URI with `TOTP`, then append it to the entry.
  - This is the most common reason people drop to the command line.
- [ ] **Next: Recognize HOTP** (counter-based) `otpauth://hotp` lines: show a "Next code" button that
      increments the counter and saves the entry, as `pass otp` does.
- [ ] **Later: Import** (the job of pass-import). Import from 1Password (`.1pux`), Bitwarden (JSON),
      KeePass and KeePassXC (XML or CSV), LastPass and Chrome or Safari (CSV).
  - Preview the entries before importing.
  - Map fields to `key: value` lines and one-time secrets to `otpauth://` lines.
  - Write each entry with `pass insert`, and pick a folder for them.
  - Delete the export file afterwards, and warn about doing so.
- [x] **Health report** (the job of pass-audit). See the 1Password and KeePassXC section for the
      details.
- [ ] **Maybe: Run user extensions.** List `.extensions/*.bash` and run them with arguments, showing
      their output. That runs arbitrary scripts, so only if extensions are enabled in pass, behind a
      warning.
- [ ] **Won't do: pass-tomb.** It needs root and loop devices, so it doesn't fit a GUI.

---

## 2. Git

The app runs git itself only for reading (`GitInfo`) and for the writes in `GitSync`. Everything here
keeps those rules: nothing decrypts without `unlock()`, history is read-only, and the only history
rewrite stays Delete Permanently.

### Sync

- [x] **Sync (pull, then push)** as one step, fast-forward only, stopping before the push if both
      sides changed.
- [x] **Sync at launch** (opt-in), in the background; a failure shows as a line under the tree.
- [x] **Incoming and outgoing changes**: fetch, then list the commits to pull and to push with the
      entries each one touches, by name only.
- [x] **Push after each change** (opt-in): a moment after each save, rename, move, duplicate, delete,
      restore or commit, pull then push, once for a burst. Failures go to the same quiet line.
- [ ] **Next: Sync on a timer** (opt-in): pull every N minutes. Skip while a sheet is open or a change
      is running, and never retry in a loop when offline. Failures go to the same quiet line, not alerts.
- [ ] **Next: Explain push and pull failures better.** `GitSyncError` already sorts stderr into a few
      cases. Add the common ones still reported raw: protected branches, a missing remote repository,
      an SSH key not in the agent, an expired HTTPS token. Each gets a sentence and a command to try.
- [ ] **Later: Help with diverged histories.** Today both-sides-changed stops and points to Terminal.
  - Offer "Rebase my commits onto the remote" when no entry was changed on both sides (pass entries
    can't be merged line by line: they're ciphertext).
  - When the same entry changed on both sides, show the two versions with the version comparison
    below, and let you pick one per entry, written with `pass insert`.
  - Never leave the store mid-rebase: abort and restore on any failure.
- [ ] **Maybe: Remotes view.** Show the remotes and their URLs, and add or change one (the first push
      with `-u` is in section 1, "Set up a git remote").
- [ ] **Maybe: Branches.** Show the current branch and switch between them. Few pass users keep more
      than one, and switching changes the whole store under the app.

### History

- [x] **Restore an earlier version** of an entry from History, with `pass insert`, after the same
      changed-on-disk check as the editor. The replaced version stays in history.
- [x] **Recently Deleted** and **Delete Permanently** (see section 3).
- [ ] **Next: Compare versions field by field.** History compares an old version with today's by field
      name only. Add a side-by-side view of two versions, values masked like the raw view until
      revealed (one reveal key, cleared on lock and selection change).
- [ ] **Next: Store activity timeline.** A window listing recent commits for the whole store: who
      changed which entries and when (`git log --name-status`, names only, nothing decrypted). Click an
      entry to open it, or its history.
- [ ] **Later: Undo the last change.** After a save, rename, move or delete made in the app, offer
      "Undo" while the commit is the newest one and not pushed. Undo writes a new commit through pass
      (restore the version, `pass mv` back, or restore the deleted entry), never `git reset`.
- [ ] **Later: Check commit signatures.** If commits are signed, show who signed each one in History
      and the timeline (`git log --show-signature`, `%G?`), and warn about unsigned or badly signed
      commits that change `.gpg-id`. Pairs with "Check signed `.gpg-id` files".
- [ ] **Later: Repository health check.** Run `git fsck` on request and in the setup checks, and
      report missing or corrupt objects in words someone can act on.
- [ ] **Maybe: Snapshots** (tags): name the current state, for example "before rotating keys", and list
      them in History. Note that Delete Permanently refuses entries a tag holds.
- [ ] **Won't do: Set up the textconv diff config** (`diff.gpg.textconv`) so `git diff` decrypts. That
      edits the user's git config, which the app never does, and decrypted diffs end up in terminals and
      logs.
- [ ] **Won't do: Stash, worktrees, submodules and merge commits.** They add states the store can be
      left in, with little value for a password store.

---

## 3. Ideas from 1Password and KeePassXC

### Security and health

- [x] **Health report** (1Password's Watchtower, KeePassXC's Database Reports). It decrypts every
      entry, like search inside entries does, only when you ask, and keeps no results after locking.
  - Weak passwords (`PasswordStrength`), reused passwords and old passwords (last changed in git).
  - Expired and expiring passwords (already shown per entry).
  - Entries without a one-time code on sites that support one (a built-in list of about 100 popular
    sites, nothing sent).
  - Plain `http://` URLs.
  - Compare passwords by hash and never show which secret matched; show entry names only.
- [x] **Breach check against Have I Been Pwned**, opt-in. Use the k-anonymity range API: send only
      the first 5 characters of the SHA-1 hash, add padding (`Add-Padding: true`), and never send the
      full hash or any name. For people who want no network access, offer an offline check against a
      downloaded hash file (as KeePassXC does).
- [x] **Hide windows from screenshots and screen sharing** (KeePassXC's screen capture
      protection). Set `NSWindow.sharingType = .none` on the main window, Quick Access and sheets, with
      a setting to turn it off. The demo capture uses `cacheDisplay`, which still works. Check first
      which capture methods respect it: newer ScreenCaptureKit-based capture may not, so describe it as
      a best effort, not a guarantee.
- [ ] **Later: A fuller list of sites with one-time codes** for the health report, for example generated
      from 2fa.directory's data (check its license first) instead of the built-in list of popular sites.
- [ ] **Later: Check that screen capture protection works** with the screenshot tool, QuickTime, and
      screen sharing in Zoom, Meet and FaceTime on current macOS, and document the results.
- [ ] **Later: Password history in the entry** (1Password's per-item password history). Reconstruct
      earlier passwords from git history (already decryptable) and show them in a "Previous passwords"
      list behind a reveal. History and Restore This Version already cover most of this; what's left is
      a list of passwords only, without opening each version.
- [x] **Recently deleted** (1Password's Archive, KeePassXC's recycle bin).
  - Deleting from a git store is already recoverable: list deleted entries from `git log --diff-filter=D`
    and offer "Restore", which checks out the file and commits it.
  - Done, plus Delete Permanently, which erases an entry from the current branch's history.
- [ ] **Maybe: Travel Mode** (1Password). Mark folders as safe for travel, and hide the rest of the
      store from the app until you turn it off. It can't remove files from disk the way 1Password
      removes vaults from a device, so it would only hide them in the app. Not worth doing unless that's
      stated clearly.

### Filling in passwords

- [ ] **Next: Auto-Type window matching** (KeePassXC).
  - Pick the entry automatically from the frontmost app and its window title: an `autotype-window:`
    field, or the entry's URL host matched against the browser's current tab (read through
    Accessibility).
  - A global hotkey types into the matching entry, and asks when more than one matches.
- [ ] **Later: Browser extension** (KeePassXC-Browser, 1Password in the browser): fill logins in
      Safari, Chrome and Firefox from the store.
  - Use native messaging to a small helper, which needs Developer ID signing.
  - Match on the `url:` field.
  - Every request needs the app unlocked, and the extension must be paired.
- [ ] **Later: AutoFill provider** (1Password's Universal Autofill, macOS Passwords). This is an
      `ASCredentialProviderExtension`, so passwords appear in Safari and app sign-in fields. It needs
      the App Sandbox for the extension, a Developer ID and an app group. The extension can't run
      gpg itself, so the main app must answer it over XPC. Already on the roadmap as version 3.
      Plan: [docs/autofill-plan.md](docs/autofill-plan.md).
- [ ] **Maybe: Passkeys** (1Password, KeePassXC 2.7+). There's no pass convention for storing passkeys.
      It needs a format (for example a `passkey:` field holding a COSE key) and the AutoFill provider.
      Hold off until other pass clients agree on a format.

### Organizing and entry types

- [x] **Entry templates** (1Password's categories, such as Login, Credit Card, Secure Note,
      Identity, Bank Account, Wi-Fi, SSH Key, API Credential and Software License). "New Entry" offers a
      template that fills in `key:` lines, for example `card number:`, `expiry:` and `cvv:`, with secret
      keys masked. These are still plain pass entries, so other clients read them fine.
- [x] **Custom field types in the viewer.**
  - Recognize `phone:`, `email:` (as mailto), address, and month/year card expiry.
  - Add actions: call, open in Maps, and copy without spaces for card numbers.
- [ ] **Later: Links between entries** (1Password's related items, KeePassXC's `{REF:…}`). Support a
      `see: other/entry` field that opens the other entry, and in Auto-Type, a `{REF:path:field}`
      placeholder that reads another entry's field.
- [x] **Website icons** (1Password, KeePassXC). Show a small site icon from the entry's `url:` in
      the tree. Fetching them reveals which sites you use, so make it opt-in. Fetch from the site itself,
      not a third-party service. Cache icons outside the store and never commit them.
- [ ] **Maybe: Sharing an entry** (1Password's share links). pass shares through recipients and git, not
      links. The closest fit is "Share folder with…", which adds a recipient to a folder's `.gpg-id`
      (see "Manage who an entry is encrypted for"). Never build a hosted link service.

### Developer features

- [ ] **Next: SSH agent** (1Password's SSH agent, KeePassXC's SSH Agent integration). Already on the
      roadmap.
  - Load keys stored in entries (`ssh-key:` field or binary attachment) into `ssh-agent` with
    `ssh-add -` on stdin, never as a temporary file.
  - Optional lifetime (`-t`), and remove them on lock (`ssh-add -d`).
  - Show which keys are loaded.
- [ ] **Later: Secrets for the command line** (1Password's `op run`, secret references). The pass command
      line already does this, so it's covered outside the app. Instead, document recipes, for example
      `export TOKEN=$(pass show api/token | head -1)`.
- [ ] **Maybe: Git commit signing with a key in the store.** This would depend on the SSH agent. Low
      demand.

### Unlocking and devices

- [ ] **Later: Hardware keys** (KeePassXC's YubiKey challenge-response). For pass this is gpg's job: a
      YubiKey with OpenPGP works today through gpg-agent and `pinentry-mac`. Document it, and make the
      setup check recognize smartcard keys (`gpg --card-status`).
  - Classify smartcard errors from gpg's stderr into plain sentences: "Insert your security key",
    "Touch your key", and a PIN that is blocked (with `gpg --card-edit` → `unblock` as a command to copy).
- [ ] **Won't do: Apple Watch unlock and cloud sync.** Sync is git's job in pass. Watch unlock is
      covered by `LAContext` on Macs that support it, with no extra work.

---

## 4. Housekeeping

- [x] **App icon.**
- [x] **Changelog** (`CHANGELOG.md`, Keep a Changelog format).
- [ ] **Next: Developer ID signing and notarization** (already in the README roadmap). Without them,
      every upgrade asks for Open Anyway and resets the Accessibility permission. The browser extension
      and AutoFill both need them too. The release workflow and `scripts/release.sh` are ready: what's
      missing is an Apple Developer Program membership, a Developer ID Application certificate, an App
      Store Connect API key, and the six repository secrets that hold them.
- [ ] **Next: Release notes from the changelog.** Have the release workflow copy the version's
      `CHANGELOG.md` section into the GitHub release, so the two never differ.
- [ ] **Next: Mention new versions.** Check the GitHub releases feed (opt-in, or with Homebrew's
      `livecheck`) and show "Version X is available: `brew upgrade --cask pass-macos`". Don't build an
      auto-updater: Homebrew owns the install.
- [ ] **Next: Accessibility audit.**
  - VoiceOver labels for icon buttons, git marks, strength meters and the masked password field.
  - Full keyboard use of the tree, including moving items without drag and drop.
- [ ] **Later: Localization.** Put all user-facing strings in a string catalog. The parsing of
      `LC_MESSAGES=C` stderr is unaffected.
- [ ] **Later: Run the demo checks in CI** (edit, watch and lock checks). They need a GUI session, so use
      a macOS runner with a logged-in session.
- [ ] **Later: Export** (KeePassXC's CSV, HTML and XML export, and the opposite of import). Only to a
      file you choose, and warn that it's unencrypted. Low priority: the store is already plain files
      and git.
- [ ] **Maybe: Linux and Windows.** Out of scope for a native macOS app. qtpass covers other platforms.

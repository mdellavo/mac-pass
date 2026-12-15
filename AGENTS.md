# AGENTS.md

Guidance for AI coding agents working in this repository.

## What this is

Pass for macOS (repo and cask `pass-macos`, executable target `PassForMacOS`) is a native macOS (SwiftUI) front end for [pass](https://www.passwordstore.org/).
It **wraps the user's installed `pass` and `gpg`**: it never handles private keys or
passphrases itself. Passphrase prompts come from `gpg-agent` via `pinentry-mac`.

- Distribution: Homebrew cask, Developer ID signed and notarized. **Not** the Mac App Store,
  so the app is not sandboxed (it must reach `~/.gnupg` and `gpg-agent`).
- The app reads, adds and edits entries, generates passwords and passphrases, organizes the store
  (rename, move, delete, new folders) and runs git commit, fetch, pull and push.

## Build and test

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer  # if xcode-select points at the Command Line Tools
swift build
swift test                 # Swift Testing; integration tests need gpg and pass installed
scripts/build-app.sh       # produces dist/Pass for macOS.app (ad-hoc signed; UNIVERSAL=1 for arm64+x86_64)
scripts/release.sh 1.0.0   # Developer ID sign + notarize + zip + cask (needs credentials)
```

Run `swift test` before finishing any change. Keep the build free of warnings.

## Layout

- `Sources/PassCore`: no UI. Tool discovery (`Configuration.swift`), child processes
  (`ProcessRunner.swift`), store scanning, path safety and search (`Store.swift`), entry
  parsing (`Entry.swift`), decryptors and errors (`Decryption.swift`), setup checks
  (`Diagnostics.swift`), search syntax (`SearchQuery.swift`), tags and expiry, git history
  (`EntryHistory.swift`), Auto-Type sequences (`AutoType.swift`). Put logic here so it can be tested.
- `Sources/PassForMacOS`: SwiftUI app. `AppModel` (`@MainActor @Observable`) owns all state; the views
  read it from the environment.
- `Tests/PassCoreTests`: unit tests, plus `IntegrationTests` that create a throwaway
  `GNUPGHOME` and store under `/tmp/mpt.*` and delete them afterwards.

## Screenshots and website

- `docs/` is the GitHub Pages site (`docs/index.html`, served from `main` /docs) and holds the README images.
- `scripts/capture-screenshots.sh` regenerates `docs/images`. It builds a demo store with fake entries
  (`scripts/make-demo-store.sh`), then runs a debug build under a separate bundle id with
  `PASS_MACOS_DEMO_OUTPUT` set. `DemoDirector` (`Sources/PassForMacOS/DemoCapture.swift`, `#if DEBUG` only)
  scripts the UI and draws each window with `cacheDisplay`, so no Screen Recording permission is needed.
  Re-run it after UI changes. Never point it at a real store.

## Security rules (do not break these)

- **Never pass secrets as process arguments.** Use stdin and stdout pipes (`ProcessRunner`).
- **Never touch the user's real `~/.gnupg` or `~/.password-store` in tests.** Use `TestSandbox`.
- **Never log, print or persist decrypted content.** Decrypted data lives only in `AppModel.detail` (and `historyVersion`)
  and is dropped when the selection changes or the app locks (`AppModel.lock`).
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
- **Git reads go through `GitInfo`** (`GIT_OPTIONAL_LOCKS=0`, never writes). The only git writes are in
  `GitSync`: commit, fetch, pull (`--ff-only`, never merges), push, and permanent deletion (`HistoryScrub.swift`), with no prompts (`GIT_TERMINAL_PROMPT=0`,
  SSH `BatchMode`) and a timeout on network commands.
- **Store changes go through `pass`** (`StoreEditor`): `pass mv`, `pass cp` (Duplicate) and `pass rm`, so entries are re-encrypted
  for the destination's `.gpg-id` and committed. Names are checked by `StoreEdit` (no `/`, no leading `.`);
  destinations that exist are refused, never overwritten. Without git, deletes go to the Trash. Deletes
  are always confirmed. Tests must not touch the real Trash: pass a `trash` closure to `StoreEditor`.
- **The app's own renames are queued before `pass mv` runs** (`AppModel.expectRename`) and applied in the
  same update as the rescanned tree; otherwise the sidebar drops the selection.
  Sync at launch (`syncOnLaunch`, opt-in) runs only git, so it works while locked; its failures go to
  `syncProblem` (a line under the tree), never an alert at launch. Push after each change
  (`pushAfterChanges`, opt-in) is the same sync, started by `storeChanged()`: call it after every new kind
  of store change the app makes. It waits 2 seconds so a burst pushes once, never cancels a push that
  started, and doesn't retry.
  `PASS_MACOS_DEMO_SCENARIO=edit-check scripts/capture-screenshots.sh` tests editing and git end to end,
  including what the sidebar actually draws (rows rendered and read with Vision OCR).
- **`StoreNode` equality compares the whole node, children included.** SwiftUI skips redrawing rows whose
  node is unchanged, so id-only equality left folders showing stale children after renames and moves.
- **Entries are written with `pass insert --multiline --force`, text on stdin** (`StoreEditor.insert`). New
  entries check the name is free first (without `--force`, pass would read its overwrite answer from the
  same stdin as the secret). The editor keeps everything after the password line verbatim (`EntryDraft`,
  including `\r\n`). Edits compare the file's `FileStamp` before saving and refuse if it changed. After saving,
  `showSaved` shows the written text without decrypting again. Replace Password (`replaceCurrentPassword`) is
  the same path: the open entry's text with only line 1 changed, the same `FileStamp` check, then `showSaved`.
  Templates (`EntryTemplate`) only pre-fill the editor; new entries drop template fields left empty.
- **The editor draft and generated values are secrets**: they live in `AppModel.editorDraft` and
  `generatedValue`, not view state, and are cleared on close and on lock. The editor's password shows the
  fixed `PassEntry.mask` until focused, its strength estimate only while editing or revealed, and its
  details blur while the app is inactive. Opening the editor counts as revealing (`whenAuthorized(.reveal)`).
  Generated values are shown in full on purpose: they are new and not stored yet.
- **Generators use `SystemRandomNumberGenerator` and `random(in:)`** (`PasswordGenerator`,
  `PassphraseGenerator`). `Wordlist` is the EFF Large Wordlist (CC BY 3.0 US, credited in the README and the file); keep it
  complete and unchanged (7,776 words, which the tests check).
- **Favorites and recents store entry paths only**, in UserDefaults. Never contents.
- **TOTP codes are shown unmasked** (they expire), but the otpauth secret is never displayed
  except on purpose, as a setup QR code.
- **Store changes are followed, not guessed** (`StoreWatcher`, `StoreChange`): FSEvents rename pairs move
  the selection, favorites, recents and expanded folders (`PathRename.apply`). A changed entry file shows a
  banner (`FileStamp`); the app never decrypts again on its own, which could prompt for a passphrase.
  `scripts/capture-screenshots.sh` with `PASS_MACOS_DEMO_SCENARIO=watch-check` tests this end to end.
- **Leave ⌘C alone** so it still copies selected text. Entry shortcuts use ⇧⌘C and ⌥⌘C.
- **Search filters never touch secrets** (`SearchQuery`): filters on passwords, secret fields or OTP
  secrets are refused, and only `folder:` runs without decrypting.
- **History decrypts through pipes only** (`EntryHistory`): `git show` output goes to `gpg --decrypt`'s
  stdin. The old version lives in `AppModel.historyVersion` and is cleared on lock and selection change.
- **Restoring an earlier version** (`AppModel.restoreHistoryVersion`, `StoreEditor.restore(_:over:)`) decrypts it
  again from git through pipes and writes the bytes with `pass insert --force` over the open entry, after the
  same `FileStamp` check as the editor, then shows it with `showSaved` (only if `lockGeneration` didn't change).
- **Incoming and outgoing changes** (`GitInfo.pendingChanges`, `RemoteChangesSheet`) are read-only `git log`
  with `--relative`: commit details and entry names only, never contents. The sheet's fetch failure stays
  in the sheet (`remoteChangesProblem`); the lists are dropped when it closes.
- **Field types** (`EntryParser.kind`, `PassEntry.Field.phoneURL`, `emailURL`, `mapsURL`, `digitsOnly`): links are
  built only from fields already shown, never from secrets. `mailto:` accepts one plain address (no `?`, `&`
  or `%`, so no added recipients or body), `tel:` only a number. Copy Without Spaces is a sensitive copy.
- **Who can read a folder** (`Recipients`, `StoreEditor.setRecipients`, `AppModel.changeRecipients`,
  `RecipientsSheet`): `pass init --path=<folder> -- <keys>` (an empty list hands a subfolder back to its parent's
  keys), after `authenticate`. pass decrypts and re-encrypts inside its own process; the app only counts rewritten
  files for progress and accepts the open entry's new `FileStamp`, since its contents didn't change.
- **Several stores** (`StoreList`, `AppModel.switchStore`, `storeDidSwitch`): the list holds names and paths
  only, in UserDefaults; `""` is pass's default store. Favorites and recents use `StoreList.scopedKey` (the
  default store keeps the plain keys). Every store change, from the switcher, Settings or setup, goes through
  `applySettings`, which calls `storeDidSwitch` to drop the other store's editor, history, health report,
  search and sheets. Add new per-store state there. Removing a store only forgets it.
- **Keys** (`KeyManagement.swift`, `KeyViews.swift`). `RecipientCheck` reads recipients with
  `gpg --list-only --decrypt-files` (`ENC_TO` key ids, `--pinentry-mode cancel`): it never decrypts and writes
  nothing, and it compares whole keys (any subkey counts), never flagging folders you were never given. Its
  results join the health report as `.wrongKeys`; the fix is `reencryptFolder` (`pass init -p` with the
  folder's own `.gpg-id`). `KeyImport` previews with `--import-options show-only` and imports those same bytes,
  refuses secret keys, and never signs or trusts a key (show `gpg --lsign-key` to copy). Its Web Key Directory
  lookup uses https only, an ephemeral session, redirects within the site, no key servers, and keeps only keys
  with a user id for the address asked. `KeyRotation.plan` rewrites only `.gpg-id` lines that resolve to the
  old key; `AppModel.replaceKey` authenticates once, runs `pass init -p` per folder (deepest first) and stops at
  the first failure (`KeyRotationError` lists what's done). `KeyExpiryCheck` reads `gpg --list-keys` only, for keys
  named in any `.gpg-id` (yours and teammates'), and keeps expired user ids so email lines still match. Its
  warnings go to the setup check, the line under the tree (`keyExpiryWarnings`, refreshed with the setup check
  and when the app comes back after 6 hours) and the health report. Fix commands are shown, never run.
- **Store setup** (`StoreSetup`, `StoreSetupSheet`): new stores go through `pass init -- <fingerprints>` and
  `pass git init`; clones through `GitSync.clone` (`-c protocol.ext.allow=never`, `--` before the address, a
  timeout, and nothing left behind on failure). `StoreSetup.validateRemote` refuses options, `transport::`
  helpers, spaces and passwords in the address. Destinations must be new or empty. Afterwards `useStore`
  points the setting at it (cleared for pass's default location). New keys (`StoreSetup.generateKey`,
  `NewKeySheet`) use `gpg --batch --quick-generate-key -- <user id>` with no passphrase option, so gpg-agent
  asks through pinentry and the app never sees the passphrase; existing user IDs are refused.
- **Binary entries are previewed from memory** (`BinaryContent`, `BinaryEntryView`) behind a reveal key.
  Never write them to a temporary file, Quick Look included.
- **Nothing decrypts while `AppModel.isLocked`.** With `unlockWithTouchID` on (the default) the app starts
  locked and `lock` locks it; only `unlock` (Touch ID or the login password) clears it. Every new path that
  decrypts must call `await unlock()` first, as `quickCopy`, `quickAutoType` and `startContentSearch` do.
  Weakening a Touch ID setting while locked goes through `allowWeakeningSecurity`.
  Anything that awaits (Touch ID, pass, gpg) and then shows or copies a secret compares
  `AppModel.lockGeneration` before and after, and stops if a lock happened meanwhile.
  `hasDecryptedContent` counts every secret on screen (editor, Large Type, old versions, generated
  values), so screen lock, sleep and idle lock clear them all.
  `PASS_MACOS_DEMO_SCENARIO=lock-check` tests this, answering the prompt with `demoAuthenticator`.
- **Touch ID gates go through `AppModel.whenAuthorized` / `authorize`**. Any new way to show, copy or
  type a secret must use them (`sensitive: true` for copies).
- **Permanent deletion is the only history rewrite** (`GitSync.planScrub`, `scrub`, `forcePush`). It runs
  only from `ScrubSheet`, after the plan is shown, the entry's name is typed and `authenticate` succeeds. It
  fetches first and refuses with uncommitted changes, commits to pull, a merge or rebase in progress, a
  detached HEAD, or any other branch, tag, remote branch or stash containing the entry (only the current
  branch is rewritten, and only its and HEAD's reflogs are expired: never `--all`, which holds stashes);
  it checks HEAD and the remote again right before rewriting; follows `pass mv` but never a copy;
  never touches a path in HEAD (so never a current entry) or a copy's source; passes paths to
  `filter-branch` as environment variables with `GIT_LITERAL_PATHSPECS`; then deletes `refs/original`,
  expires reflogs and prunes. The force push is `--force-with-lease` pinned to the remote commit seen
  before the rewrite; if it fails it waits in `pendingForcePush`. Never force push anything else.
- **Recently Deleted reads git, writes through pass** (`DeletedEntries`): the list comes from `git log
  --diff-filter=D` (read-only, `GitInfo`), leaving out `pass mv` commits and paths that exist again. Restore
  (`StoreEditor.restore`) pipes the last version from `git show` into gpg and on into `pass insert`, after
  `unlock()`. The decrypted last version uses `historyVersion`, so lock and selection changes clear it.
  Tree ids start with `DeletedEntry.idPrefix` (`trash:`), which is never a store path.
- **The health report keeps names, not secrets** (`HealthAudit`): it decrypts like content search (after
  `unlock()`, only when asked), compares passwords by SHA-256 inside `run`, and the `HealthReport` holds entry
  paths and labels only. It is cleared on lock.
- **The breach check is opt-in and sends 5 hex characters per password** (`PwnedPasswordsAPI`: k-anonymity
  range API, `Add-Padding`, ephemeral session). The offline mode (`OfflinePwnedFile`) never uses the network.
- **Site icons are opt-in** (`SiteIconCache`): fetched only from the site itself over https (no third-party
  icon service, no cookies, http redirects refused; icon links and redirects must stay on the site's
  host or its subdomains, `SiteIconCache.isOnSite`), never for local hosts, cached in `~/Library/Caches` by
  a hash of the host, and deleted when the setting is turned off. Hosts come from entry names and `url:`
  fields already decrypted; never decrypt just to find an icon.
- **Windows are hidden from screen capture** by default (`ScreenCaptureProtection`, `sharingType = .none`).
  New windows get it automatically; the demo capture still works because it draws with `cacheDisplay`.
- **Auto-Type checks its target before every keystroke** (`AutoTyper`) and never types into pinentry,
  system auth dialogs or this app. It counts as a copy for Touch ID.

## Conventions

- Swift 6 language mode with strict concurrency. Types in `PassCore` are `Sendable`.
- Target macOS 14. Prefer SwiftUI; drop to AppKit only where needed (pasteboard, NSOpenPanel,
  activation policy).
- Child processes get their environment from `PassConfiguration.processEnvironment()`
  (Homebrew `PATH`, `PASSWORD_STORE_DIR`, `LC_MESSAGES=C` so stderr can be classified).
- Entry format follows pass conventions: line 1 is the password, `key: value` lines are fields,
  `otpauth://` lines are TOTP, everything else is notes.

## Roadmap

Add user-visible changes to `CHANGELOG.md` under Unreleased; a release moves them under its version.
`TODO.md` lists the planned features with priorities (Next, Later, Maybe, Won't do) and their security
notes. Tick items off there when they ship.

- M0 (scaffold, setup checks) and M1 (tree, decrypt, detail and raw view): done.
- M2 (SecureClipboard, Entry menu shortcuts, lock on demand, screen lock, sleep or idle, Security settings): done.
- M3 (`FuzzyMatcher` / `StoreSearch`, opt-in `ContentSearch`, FSEvents `StoreWatcher`): done.
- M4 (`MenuBarExtra`, `QuickAccessPanelController` and Carbon `GlobalHotKey`, Dock toggle, `SMAppService` login item): done.
- M5 (`TOTP`, Large Type and QR sheet, favorites and recents, `GitInfo` details and status,
  `scripts/release.sh`, `packaging/pass-macos.rb.template`, CI and release workflows): done.
  Releases are unsigned (ad-hoc) until there is a Developer ID: `release.sh` and the workflow sign and
  notarize only when `SIGN_IDENTITY` is set, and otherwise add `packaging/unsigned-note.txt` to the cask.
  An unsigned release needs only the `mdellavo/homebrew-tap` repo (and a `TAP_TOKEN` secret to update it
  from CI). Don't reuse the old name "MacPass": it belongs to an unrelated KeePass app in homebrew/cask.
- v1.x: done. Auto-Type (`AutoType`, `AutoTyper`), entry history (`EntryHistory`), field search syntax
  (`SearchQuery`), tags and expiry (`TagsAndExpiry.swift`), binary previews (`BinaryContent`), Touch ID.
- v2: done so far: rename, move (drag and drop), delete, new folders, git commit/fetch/pull/push, git
  marks in the tree, unlock with Touch ID, add and edit entries, password and passphrase generator.
  Health report, breach check, site icons and screen capture protection (`HealthReport.swift`,
  `Breach.swift`, `Sites.swift`, `SiteIcons.swift`; `PASS_MACOS_DEMO_SCENARIO=health-check` tests them end
  to end). Still to do: ssh-agent, import.

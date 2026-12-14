# Plan: AutoFill for Safari and other apps

Status: proposal, not started. Roadmap: version 3 (see the README and `TODO.md`).

macOS lets a password manager provide passwords to Safari and to apps' sign-in fields through an
**AutoFill credential provider extension**. Once the user turns it on in System Settings ▸ General ▸
AutoFill & Passwords, Pass for macOS would appear next to Apple's Passwords wherever a login field offers
suggestions.

The hard part is that the extension has to be sandboxed, but gpg can't run inside the sandbox. So the
plan is built around a small extension that asks the main app for one password at a time.

## How it would work

```
Safari / app sign-in field
        │  (system asks for credentials for "github.com")
        ▼
AutoFill extension (sandboxed, no gpg, no store access)
  - shows a picker of matching entries, unlocks with Touch ID
        │  XPC, over a channel only our own signed code can use
        ▼
Pass for macOS helper (not sandboxed, runs at login)
  - matches entries, decrypts ONE entry via pass/gpg (pinentry-mac as usual)
  - returns username + password for that request only
```

- **Extension:** uses Apple's `ASCredentialProviderViewController`. It holds nothing between requests:
  it receives one username and password, hands them to the system, and forgets them.
- **Helper:** a login item that offers an XPC service. It runs from the same code as the main app, so
  locking, Touch ID, and "nothing decrypts while locked" all still apply. It checks that each caller is
  our own extension before answering.
- **Matching:** lives in PassCore, so it can be unit-tested.
  - It compares the requested site with each entry's `url:` field, or its name when the name is a
    domain (`github.com`).
  - Subdomains match their parent domain: `accounts.google.com` matches `google.com`.
  - It reuses `SiteHost`, which the health report already uses.

## Phases

### 0. Prerequisites and a quick test (do this first)

- **Developer ID is required.** App groups, the XPC channel and the AutoFill entitlement all need a real
  Team ID, so ad-hoc signed builds can't do this. Signing is already the top housekeeping item in
  `TODO.md`.
- **The biggest risk:** confirm that Apple lets the AutoFill entitlement go into a **Developer ID**
  provisioning profile, meaning outside the Mac App Store. If it doesn't, the plan as written can't ship
  through Homebrew; see [the fallback](#if-apple-wont-allow-the-entitlement-outside-the-app-store).
- **Build system:** SwiftPM can't build app extensions. Add an Xcode project (or XcodeGen) for the app,
  helper and extension, keep PassCore as a Swift package, and update `build-app.sh` and the release
  workflow.
- **Quick test:** a minimal extension that asks the helper over XPC and fills a hard-coded password into
  a test page in Safari.

### 1. Passwords

- When you click a login field, a picker opens:
  - It lists entries that match the site first, with a search field to find any other entry.
  - It shows site icons if that setting is on.
  - It asks for Touch ID if the app is locked.
- Choosing an entry fills the username and password. The helper decrypts only that entry.
- The "fill without asking" path always says that interaction is required, so every fill shows the
  picker and goes through Touch ID. That's the safe default.
- PassCore tests cover matching. A demo check covers the helper's side (calling the XPC service
  directly).

### 2. Suggestions above the keyboard (opt-in)

- Apple can show "alex-dev — github.com" right in the field, but only if the app gives macOS a list of
  (site, username, entry path) for every entry ahead of time.
- That list sits **unencrypted in the system's store**, and building it means decrypting every entry
  once, like the health report does. So it's off by default, with a clear explanation, and cleared when
  you turn it off.
- It's refreshed after store changes. The app never decrypts on its own to refresh it; changes are
  picked up the next time you run it.

### 3. One-time codes

- macOS 15 lets a provider fill verification codes. The code would come from the entry's `otpauth://`
  line, which the app already reads.
- The app targets macOS 14, so this would be macOS 15 or later only. Check the exact API before
  committing to it.

**Not planned:** passkeys. pass has no format for storing them (`TODO.md` already lists this as Maybe).

## Security rules to add to AGENTS.md

- The extension never stores, logs or caches anything; it gets one username and password per request.
- The helper answers only to callers signed with our Team ID and the extension's bundle ID, decrypts only
  after `unlock()`, and goes through `whenAuthorized` for each fill.
- Nothing fills without you choosing it (phase 1). The phase 2 suggestions only show names until you
  pick one.
- The phase 2 suggestion list holds no passwords, and is deleted when the setting is turned off or the
  store changes location.

## If Apple won't allow the entitlement outside the App Store

Build a **browser extension with native messaging** instead (as KeePassXC does). The extension talks to
the same helper, so phases 0 and 1 mostly carry over. It works in Chrome, Firefox and Safari, though
Safari's version needs its own packaging. It doesn't cover sign-in fields in other apps; Auto-Type (⇧⌘V)
already handles those.

## Recommendation

Do phase 0 first. It's a small piece of work that answers the one question that decides everything:
whether the AutoFill entitlement works with Developer ID. It also gets you signing, which every later
step needs. Phase 1 is the real feature. Phase 2 is a privacy trade-off to decide on separately.

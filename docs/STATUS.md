# Status

Kept up to date for the owner and for future sessions. Spec: `docs/FEATURES.md`.

## Done (not released yet — no version published)

- **Core (`OrkestroCore`, tested on Linux, 26 tests):** JSON model that keeps unknown fields;
  Orkestro's schema-2 vault (AES-256-GCM, Argon2id master password — key derivation checked
  against Orkestro's own output), migrations, atomic writes, backups (auto/manual/update/restore),
  copy from Orkestro on first launch, merge; tree operations; UI strings en/ru (generated from
  Orkestro's tables, `tools/gen-strings.cjs`); VPN parsers and engine (same behaviour as Orkestro's
  vpn.ts, tested with fake system ops); SSH client on libssh2 (TCP with timeout, host key SHA256,
  password + keyboard-interactive, pty shell loop) tested against a real sshd in CI.
- **App (`OrkestroApp`, macOS only, not compiled yet — waiting for the first macOS build):**
  window with tabs in the title bar, sidebar tree (selection, disclosure, drag and drop, inline
  rename, context menu, arrow keys), toolbar (custom buttons, sizes, labels, "More"), Home
  (search, totals, status line), connection and folder editors (all tabs), Settings (all sections),
  master password unlock, first-launch copy offer, toasts, concealed password copy with 60 s clear,
  menus, VPN controller (polling 3 s / 15 s / never when minimized, tab bar indicator), update
  check, log file, sessions (VPN → login prompt → connect, one retry after a fresh VPN, host key
  check with the trust sheet), SSH terminal tab (SwiftTerm).
- **CI:** Tests (Linux, sshd), Release (macOS 15 runner with Xcode 26; publishes only when VERSION
  is new and RELEASE_NOTES.md has its section), Retry release build (from Orkestro).

## Next

1. Fix whatever the first macOS build reports (the app target has never been compiled).
2. Files tab: SFTP on libssh2 (Core, tested against the CI sshd), FTP/FTPS client, transfers with
   progress in the window, Dock and Finder, conflicts, open/edit with upload-back.
3. RDP: copy `native/rdp-helper` from Orkestro (owner's code), build it in the Release workflow,
   port the frame/input protocol to a Metal/CALayer view, clipboard, cursor, resize, trust.
4. Import/export .rdm and .orkestro-share (port Orkestro's src/main/rdm and share.ts to Core).
5. Terminal search (SwiftTerm find bar), Option-as-Meta check, ⌘F routing in terminal tabs.
6. Go through `docs/FEATURES.md` item by item; then 0.1 with release notes.

Everything about windows, focus, menus and keys is not checked on a Mac.

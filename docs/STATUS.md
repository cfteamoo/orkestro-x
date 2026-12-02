# Status

Kept up to date for the owner and for future sessions. Spec: `docs/FEATURES.md`.

## Done (not released yet — no version published)

- **Core (`OrkestroCore`, tested on Linux):** JSON model that keeps unknown fields;
  Orkestro's schema-2 vault (AES-256-GCM, Argon2id master password — key derivation checked
  against Orkestro's own output), migrations, atomic writes, backups (auto/manual/update/restore),
  copy from Orkestro on first launch, merge; tree operations; UI strings en/ru (generated from
  Orkestro's tables, `tools/gen-strings.cjs`); VPN parsers and engine (same behaviour as Orkestro's
  vpn.ts, tested with fake system ops); SSH client on libssh2 (TCP with timeout, host key SHA256,
  password + keyboard-interactive, pty shell loop) tested against a real sshd in CI.
- **Files core:** SFTP on libssh2 (browse connection + one connection per running transfer, cancel
  cuts the socket, keepalive, lost-connection report); FTP/FTPS on the system libcurl (explicit and
  implicit TLS, TLS session reuse, MLSD → `LIST -a` → `LIST`, certificate fetched before the
  password is sent when the check is on, one retry on a fresh connection when a transfer breaks
  before the first byte); listing parsers (MLSD, Unix, Windows/IIS); `FilesEngine` (folder-aware
  transfers, combined progress, 1–4 at a time, cancel, free local names, open/edit with upload-back
  by watching the file). Live tests against sshd and vsftpd (plain, explicit, implicit TLS) in CI.
- **Import/export core:** .rdm with RDM's built-in key (Triple DES in plain Swift, tables checked
  against OpenSSL; real RDM fixtures from Orkestro), XML ⇄ JSON in Orkestro's shape (`foreign.rdm`),
  merge (folders reused, connections updated), checked folders, export in RDM's element order;
  `.orkestro-share` (Argon2id + AES-256-GCM).
- **RDP core:** helper protocol both ways (frame reader without quadratic copying), display
  settings with inheritance, High DPI geometry and helper options, Mac key codes → scancodes
  (ISO swap), modifier mapping, wheel notches, helper process wrapper (tested with a stand-in).
  `native/rdp-helper` is Orkestro's helper (owner's C code on FreeRDP 3), built, tested and bundled
  into `Contents/Helpers` by the Release workflow.
- **App (`OrkestroApp`, macOS only, not compiled yet — waiting for the first macOS build):**
  window with tabs in the title bar, sidebar tree, toolbar, Home, editors, Settings, unlock,
  first-launch copy offer, toasts, concealed password copy, menus, VPN controller, update check,
  log, sessions, SSH terminal tab (SwiftTerm, ⌘F find bar), **file tab** (table, history,
  breadcrumbs, menus, drag from Finder, sheets, clashes, transfers panel, Dock/Finder progress,
  cards, Open in Terminal), **import/export sheets**, **RDP tab** (helper session, picture, keys,
  mouse, trackpad, cursors, clipboard text/images/files, certificate check, Connection Info).
- **CI:** Tests (Linux: sshd + two vsftpd), Release (macOS 15 + Xcode 26; FreeRDP from Homebrew
  for the helper; publishes only when VERSION is new and RELEASE_NOTES.md has its section),
  Retry release build.

## Next

1. Fix whatever the first macOS build reports (the app target has never been compiled).
2. Go through `docs/FEATURES.md` item by item; then 0.1 with release notes.

Everything about windows, focus, menus, keys, the clipboard and the RDP picture is not checked
on a Mac.

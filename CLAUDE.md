# Orkestro (macOS) project rules

Orkestro is a native macOS connection manager (Swift, AppKit + SwiftUI). Until 0.89 it was named
Orkestro X; the repository keeps the name `orkestro-x`. The spec is `docs/FEATURES.md`: every
feature that 1.0 must have. The old Electron app (`cfteamoo/orkestro`, now Orkestro Classic) is no
longer the reference (the owner, 13.12: "мы давно его опередили"); the Windows app
`cfteamoo/orkestro-w` is the one to compare with — solutions worth adding are looked for there.

- Talk to the owner in **Russian**. Everything on GitHub — commit messages, release notes,
  README, docs, code comments and test names — is in **English**.
- The UI has two languages: **English (default)** and Russian. Every UI string lives in
  `Sources/OrkestroCore/L10n/Strings+en.swift` and `Strings+ru.swift` under the same key
  (`tools/addstrings.py key 'English' 'Русский'` adds to both). No UI text hard-coded in views.
- Without the owner's explicit "делай" — no code, commits, pushes or builds. A list of planned work
  is not a go-ahead. If a message looks like a go-ahead but has no "делай", ask first.
  "делай" counts only when it is the very last word of the message; anywhere else in the
  message it is not a go-ahead, and nothing is started.
- Never enter passwords or credentials.
- **Only made-up names, addresses and logins** in tests, examples, fixtures, docs, code comments,
  commit messages and release notes: never a real client, company, server, VPN, IP address, host
  name or username, also not "as an example from a real Mac". Use Acme, Ромашка, `example.test`,
  10.0.0.x / 192.0.2.x, `admin`, `testuser`. The repository is public.
- SSH, SFTP and FTP run in `orkestro-ssh-ftp-helper` (one process per tab, in a sandbox); their
  code is the `OrkestroNet` module, which only the helper links. The app talks to the helper
  through `OrkestroCore/Net` and must not link libssh2 or libcurl itself (the build checks).
- Claude has no Mac. `OrkestroCore` (no AppKit) builds and is tested on Linux (`swift test`, also in
  the Tests workflow). The app target builds only on macOS (Release workflow). Anything that depends
  on macOS window behaviour (drag areas, focus, menus, keys, system windows) is marked
  "not checked on a Mac" until the owner confirms it.
- Versions: 0.1, 0.2 … (after 0.9 comes 0.10) are pre-releases; **1.0** = everything in `docs/FEATURES.md` works and the owner has checked it. After
  1.0 there are two kinds: **releases for everyone** 1.0, 1.1, 1.2 … (step 0.1) and the **betas**
  before each of them, 1.1-beta1, 1.1-beta2 … (they come before 1.1). The version is in `VERSION`
  (`0.N.0` → `v0.N`; `1.1.0-beta2` → `v1.1-beta2`; `scripts/version.sh` prints the short form).
- A beta is a push to `main` with a new version: built on the owner's Mac, marked "pre-release";
  the workflow creates the tag. Every 0.N is a beta. A build that fails doesn't use a number. If
  an older Release run is still waiting for a Mac, cancel it before pushing a new version.
- A release for everyone is never a push: the owner starts the "Release for everyone" workflow
  (or says "выпускай релиз"). It rebuilds the current beta on GitHub's macOS 26 machine under the
  release's number (a 0.N becomes 1.0, 1.1-betaN becomes 1.1) and marks it "Latest". What the
  owner's Mac builds needs its own, newer macOS; the app offers betas only to those who turned
  "Get beta versions" on, and never a build that needs a newer macOS than the Mac has.
- Before every release for everyone (the owner's "выпускай релиз"), start "Check on macOS 26" on
  main by hand (`gh workflow run check-macos26.yml --ref main`) and wait until it is green: that
  is the release's own build (GitHub's macOS 26 machine, its Xcode and Swift). Only then start the
  release. It failed: tell the owner, fix only after "делай". It is not started by pushes: betas
  build on the owner's Mac alone (the owner, 17.12).
- Update `RELEASE_NOTES.md` before a release (its first section becomes the release text).
- Minimum macOS: 26 (releases for everyone; a beta needs the macOS of the Mac that built it).
  Apple Silicon only.
- Data: `~/Documents/Orkestro/Connections.orkestro` (the Orkestro format, schema 2), always
  locked by a password: a default one the app makes for each file (`DefaultPassword`; it lies as
  `Connections-password-<computer>.txt` among the backups) or the user's own; this Mac's copy of its
  key is `~/Library/Application Support/Orkestro/master.key`. `vault.key` is the key of
  a file of before 0.61 (read once, then removed). Bundle id `com.cfteamoo.orkestro.native` — never change it.
- RDP uses the app's own helper (`native/rdp-helper`, C on FreeRDP 3, the owner's own code) as a
  separate process.
- New settings default to how things look "out of the box". Our own code only: nothing copied
  from Conduit.
- Small change: run only the affected tests. Large change: the whole suite before a build.

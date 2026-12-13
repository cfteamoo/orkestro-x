# Orkestro

A native macOS connection manager for Remote Desktop, SSH and FTP/SFTP (Swift, AppKit + SwiftUI).

**Orkestro for Windows**: [cfteamoo/orkestro-w](https://github.com/cfteamoo/orkestro-w).

- **Remote Desktop** on FreeRDP 3, in a helper process of its own, in a sandbox: NLA,
  certificates, clipboard with files in both directions, sound.
- **SSH** in a terminal drawn by SwiftTerm.
- **Files** over SFTP, FTPS and FTP: browse, upload and download (drag and drop with Finder),
  rename, delete. SSH, SFTP and FTP run in a helper process per tab, in a sandbox.
- **Connection tree** with folders, drag and drop, search; sessions in tabs.
- **VPN without a separate client**: the VPN connections already set up in macOS (System Settings →
  VPN) are set once on a folder; Orkestro connects the right one before a session and
  disconnects it after the last tab.
- **Passwords encrypted** (AES-256-GCM, key from the password with Argon2id). Every file has a
  password: one the app makes or your own; this Mac can remember it.
- **Backups** of the connections file, restore, a folder of your choice.
- **Sharing** with another Orkestro: `.orkestro-share` files, encrypted with their own password.
- **Remote Desktop Manager**: import and export of `.rdm` files, passwords included.
- **Updates**: checks this repository's releases; beta versions if you turn them on.
- English and Russian.

Connections are kept in `~/Documents/Orkestro/Connections.orkestro`. The file formats are the
same as in Orkestro for Windows: files and `.orkestro-share` exports open in both.

Builds so far are pre-releases (0.N): see [Releases](https://github.com/cfteamoo/orkestro-x/releases)
and `RELEASE_NOTES.md`. What 1.0 must do is in `docs/FEATURES.md`; where things stand is in
`docs/STATUS.md`.

## Screenshots

<img src="docs/screenshots/main-window.png" width="860" alt="The main window: the connection tree">

### Appearance

Almost everything in the window can be set: the tree's order, the icons' colour, weight and size,
the text's size and weight, row height and contrast, the tabs' style, size and colours, the
background, the toolbar.

<img src="docs/screenshots/appearance.png" width="860" alt="Settings: Appearance">

### Remote Desktop

The options of FreeRDP at hand: full Retina resolution, picture scale, resolution, colour depth,
graphics mode (GFX with H.264, without H.264, classic) that a folder or a connection can override,
drawing with Metal or Core Graphics.

<img src="docs/screenshots/rdp-settings.png" width="430" alt="Settings: RDP">

### VPN

No separate VPN client: Orkestro uses the VPN connections already set up in macOS. A VPN is set
once on a folder; before a session the app connects it and waits for it, after the last tab it
disconnects it. It can disconnect another company's VPN first and asks before switching.

<img src="docs/screenshots/folder-vpn.png" width="430" alt="A folder's properties: its VPN"> <img src="docs/screenshots/vpn-settings.png" width="430" alt="Settings: VPN">

### SSH, SFTP and FTP

A terminal for SSH; files over SFTP, FTP and FTPS in a tab of their own, opened from the SSH
connection in one click.

<img src="docs/screenshots/ssh.png" width="860" alt="An SSH session">

<img src="docs/screenshots/sftp.png" width="860" alt="Files over SFTP">

### Menus

<img src="docs/screenshots/menu-rdp.png" width="182" alt="The menu of an RDP connection"> <img src="docs/screenshots/menu-ssh.png" width="269" alt="The menu of an SSH connection">

## Requirements

- macOS 26 or newer, Apple Silicon.
- To build: Xcode 26 or newer (Swift 6.2) and, from Homebrew, `libssh2`, `freerdp`, `pkg-config`.

## Layout

| Path | What |
| --- | --- |
| `Sources/OrkestroCore` | Everything without AppKit: model, vault, SSH, files, VPN, import/export, RDP protocol. Builds on Linux too. |
| `Sources/OrkestroNet` | The network code: SSH and SFTP (libssh2), FTP (libcurl), the helper's side of its conversation with the app, its sandbox. Linked by the helper only. |
| `Sources/OrkestroNetHelper` | `orkestro-ssh-ftp-helper`: SSH, SFTP and FTP for one tab, in a process of its own, in a sandbox. |
| `Sources/OrkestroApp` | The macOS app. |
| `native/rdp-helper` | The RDP helper: C on FreeRDP 3, one process per RDP session. |
| `Tests/OrkestroCoreTests` | Tests of the core. |
| `scripts`, `.github/workflows` | The app bundle, the .dmg, CI. |

## Build

```sh
brew install libssh2 freerdp pkg-config

# The RDP helper with its libraries
export PKG_CONFIG_PATH="$(brew --prefix freerdp)/lib/pkgconfig:$(brew --prefix)/lib/pkgconfig"
bash native/rdp-helper/build.sh
python3 native/rdp-helper/bundle.py native/rdp-helper/build/orkestro-rdp-helper native/rdp-helper/dist

# The app and the .dmg (in dist/)
export PKG_CONFIG_PATH="$(brew --prefix libssh2)/lib/pkgconfig:$(brew --prefix openssl@3)/lib/pkgconfig"
bash scripts/build-app.sh
```

The build is signed ad hoc (no Developer ID yet), so macOS asks for confirmation on first launch:
System Settings → Privacy & Security → "Open Anyway". Later versions install themselves (Update).

## Tests

```sh
swift test                        # the core; tests that need servers are skipped
bash native/rdp-helper/test.sh    # the helper (macOS, after build.sh)
```

The live tests run against a local `sshd` and two `vsftpd` (plain + explicit TLS, implicit TLS):
`.github/workflows/test.yml` shows how they are started and which `ORKX_*_PORT` variables point
the tests at them.

## Where the data is

- Connections: `~/Documents/Orkestro/Connections.orkestro` (JSON; passwords encrypted with
  AES-256-GCM), backups in `~/Documents/Orkestro/Backups`. Until 0.89 the app was named Orkestro X
  and kept them in `~/Documents/Orkestro X`; 0.90 copies them over once.
- The file is always locked by a password. Out of the box it is a default one that the app makes
  for each connections file; it lies as `Connections-password-<computer>.txt` among the backups
  (whoever has that folder can open everything) and is remembered on this Mac. Or it is your
  own: then `~/Library/Application Support/Orkestro/master.key` is this Mac's copy of the
  password's key, so the password is not asked at every start ("Remember the password on this
  Mac"), and the password itself is stored nowhere.
- Log: `~/Library/Logs/Orkestro/orkestro.log`. No passwords are written to it.

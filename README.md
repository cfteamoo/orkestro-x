# Orkestro X

A native macOS connection manager: a tree of folders and servers, tabs with RDP, an SSH terminal
and files (SFTP, FTP, FTPS), saved passwords in an encrypted file, a VPN brought up before a
connection, import from Remote Desktop Manager.

Orkestro X is the Swift (AppKit + SwiftUI) version of [Orkestro](https://github.com/cfteamoo/orkestro),
an Electron app. The two live side by side and keep separate files.

Builds so far are pre-releases (0.N): see [Releases](https://github.com/cfteamoo/orkestro-x/releases)
and `RELEASE_NOTES.md`. What 1.0 must do is in `docs/FEATURES.md`; where things stand is in
`docs/STATUS.md`.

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

The build is signed ad hoc (no Developer ID yet), so macOS asks for confirmation on first launch.

## Tests

```sh
swift test                        # the core; tests that need servers are skipped
bash native/rdp-helper/test.sh    # the helper (macOS, after build.sh)
```

The live tests run against a local `sshd` and two `vsftpd` (plain + explicit TLS, implicit TLS):
`.github/workflows/test.yml` shows how they are started and which `ORKX_*_PORT` variables point
the tests at them.

## Where the data is

- Connections: `~/Documents/Orkestro X/Connections.orkestro` (JSON; passwords encrypted with
  AES-256-GCM), backups in `~/Documents/Orkestro X/Backups`.
- The file is always locked by a password. Out of the box it is a default one that the app makes
  for each connections file; it lies as `Connections-password-<computer>.txt` among the backups
  (whoever has that folder can open everything) and is remembered on this Mac. Or it is your
  own: then `~/Library/Application Support/Orkestro X/master.key` is this Mac's copy of the
  password's key, so the password is not asked at every start ("Remember the password on this
  Mac"), and the password itself is stored nowhere.
- Log: `~/Library/Logs/Orkestro X/orkestro-x.log`. No passwords are written to it.

# Orkestro X release notes

## 0.2

- Tabs can be dragged to a new place again (the window no longer takes the drag); a line shows
  where the tab goes, past the last tab puts it at the end, Esc cancels.
- The sidebar is a Liquid Glass panel, without dividing lines.
- The toolbar's Settings button opens Settings.
- RDP: `DOMAIN\user` (or `DOMAIN/user`) in the username works, as in Orkestro; the session
  starts at the tab's size, without bars and without a jump once connected.
- Terminal caret in grey (light on dark, dark on light) instead of blue, as in Orkestro.

## 0.1

First trial build of Orkestro X, the native macOS version of Orkestro. It lives next to Orkestro
and keeps its own copy of the connections in `~/Documents/Orkestro X/`; on first launch it offers
to copy them from Orkestro (Orkestro's own files are only read).

What is in it:

- Window with tabs in the title bar, the connection tree (folders, RDP, SSH, FTP/SFTP), Home,
  connection and folder editors, Settings, master password, backups, English and Russian.
- SSH terminal tabs (SwiftTerm), with a find bar (⌘F).
- File tabs for SFTP, FTP and FTPS: browse, sort, hidden files, new folder, rename, permissions,
  delete, upload and download of files and folders (1–4 at a time), name clashes, drag and drop
  from Finder, open and edit with upload-back, Open in Terminal; progress in the tab, on the Dock
  icon and on the file in Finder.
- RDP tabs through Orkestro's FreeRDP helper: picture 1:1 or fitted, High DPI, keyboard with
  ⌘ → Ctrl, mouse and trackpad, server cursors, shared clipboard (text, images, files),
  certificate check, Connection Info, Send Ctrl+Alt+Del.
- VPN before connecting, as in Orkestro.
- Import from Remote Desktop Manager (.rdm) and from another Orkestro (.orkestro-share); export to
  both.

Nothing of this has been checked on a Mac yet: expect rough edges, especially with focus, keys,
menus, the clipboard and the RDP picture.

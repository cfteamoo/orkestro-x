# Orkestro features (spec for 1.0)

Approved by the owner on 2 Dec 2026 (Russian original in the claude.ai project
"Orkestro X — список функций"). 1.0 = all of this works and the owner has checked it.

1. **Window:** one window, tabs in the title bar next to the window buttons; size/position
   restored; resizable sidebar, hidden with ⌃⌘S (tabs leave room for the window buttons, not in
   full screen); theme system/light/dark; English (default) and Russian incl. menus; Home tab
   (search, totals, status line), hidden with ⌃⌘H; update check and install (orkestro-x releases, the .dmg's SHA-256 checked); quit/close
   question with open connections; log file.
2. **Menus:** app menu as in every Mac app (About, Settings, Check for Updates, Services, Hide, Quit), File (Add ▸ Folder ⇧⌘N, RDP ⌘N, SSH ⌥⌘N,
   FTP/SFTP; Import ⇧⌘I; export .rdm / .orkestro-share; Close Tab ⌘W; Close Window ⇧⌘W),
   Edit (+ Find ⌘F, Rename, Delete), View (sidebar, Home, terminal text size ⌘= ⌘− ⌘0, full
   screen), Tools (Send Ctrl+Alt+Del), Window, Help (GitHub, log). Help is macOS's own menu, with its search field: the owner's
   choice (3.12), because moving our own Help menu after Window made the menu bar flicker.
3. **Tree:** folders + RDP/SSH/FTP; A–Z or manual order (drag and drop); selection, double click
   (on the name: connect; on the icon: the properties), Enter, arrows; collapse all, remembered state; selection follows the active tab; live
   connections green; context menu (connect, again, SFTP, add, edit, duplicate, copy user/password,
   rename, export, delete); inline rename; toolbar with chosen buttons/order/size/labels/"More";
   search.
4. **Editors:** name, address, port, user, password, domain; folder VPN and inherited settings;
   ask-at-connect credentials (not saved); per-connection overrides (server check, RDP options,
   VPN); one row layout, Enter = default button.
5. **List look:** icon colors (accent, palette, own color; one or per type), icon weight/size,
   text size/weight/spacing, row height, contrast, rendering.
6. **Storage and security:** own vault in ~/Documents/Orkestro (the Orkestro format), always a
   password (a default one per file or your own); backups with
   list/restore/errors on Home; concealed password copy cleared after 60 s; server checks (SSH/SFTP
   keys, FTPS and RDP certificates, off by default) with a card and "remember"; safe writes.
7. **Import/export:** .rdm import (passwords when the file has no file password) with destination
   and folder choice, merge on re-import; .rdm export of all or checked folders; .orkestro-share
   import/export; password-protected .rdm detected and explained.
8. **Tabs:** a tab per session, several per connection; drag to reorder incl. to the end; tab
   context menu without switching; the chosen tab takes the keyboard; connecting screen
   (VPN → server → login, "trying again"); ended/error screen with Reconnect/Close; 15 s timeout,
   one more try right after a fresh VPN. A dropped RDP session is brought back by its tab: up to 5
   attempts 5 s apart; without the VPN or a network it waits up to 10 minutes and never dials the
   VPN itself; no attempts after an ordinary end or a refused login.
9. **RDP (own helper on FreeRDP 3):** picture in the window, keyboard (⌘ → Ctrl by default, overrides,
   keys or characters), mouse/trackpad (scroll speed), clipboard (text, files both ways, images),
   sound, NLA, High DPI, picture scale, resolution, color depth, graphics modes and performance
   flags with inheritance, remote cursor, live resize, Ctrl+Alt+Del, console session, certificate
   check, login prompt with domain, connection info, reconnect in the same tab.
10. **SSH:** terminal tab, password login, one-time prompt; themes, font size, scrollback, Option
    as Meta; search, links, copy/paste; bar after disconnect; Open Another Session. No "⌘ → Control".
11. **Files (SFTP/FTP/FTPS):** browse, hidden files, sort, new folder, rename, delete; download and
    upload files and folders, queue, 1–4 at once; name clashes replace/ask/skip; double click
    auto/download/edit; edit in an external editor with upload on save; download folder; progress
    in the window, on the Dock icon and on the file in Finder (sets under 1 MB without a card);
    open in terminal; default protocol for new connections; start folder.
12. **VPN:** per folder or connection; brought up before connecting, waits for the route; a VPN
    connected by hand is taken over; another company's VPN disconnected (on), with a question (on),
    personal VPNs left alone; disconnect after the last session / on quit; tab bar indicator with
    "Disconnect"; status checks when macOS reports a network change, and every 60 s.
13. **Notifications:** one stack at the bottom right: toasts and file transfer cards.

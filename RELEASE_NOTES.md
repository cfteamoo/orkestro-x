# Orkestro X release notes

## 1.3-beta1

- **A new colour for the tabs: Light blue** (Settings → Appearance → Tabs → Color, the last in the list).
  The tab under the pointer and the lines between and under the tabs are blue too. Light theme only.
- **"Lock dragging" is no longer in the menu of the empty space in the tree.** The lock itself stays in
  Settings → Connection List → Order, and the window that says dragging is locked can allow it for
  10 minutes or an hour.

## 1.2-beta13

- **SFTP: files from 1 MB go by up to four connections at once** (from 8 MB before), if they take longer
  than a second. On a test line with a ping of 350 ms that loses 1 to 6 % of the packets, four
  connections were 4 to 6 times faster than one.

## 1.2-beta12

- **Copying something on the Mac no longer stops files coming from an RDP server.** In 1.2-beta11 it
  still did while that server's tab was the one on screen, whatever app the text was copied in: Windows
  gives the files up as soon as it hears of a new copy on the Mac. The server now hears of it when the
  files are here. Until then what was copied can be pasted on the Mac and on other servers, on this one
  only after the download.

## 1.2-beta11

- **Files copied on an RDP server come much faster over a long way.** Orkestro asked for a file in
  pieces of 256 KB, one at a time, and waited a whole round trip before each. Now the next pieces are
  asked for ahead, as many as the connection brings in about a second. On a test line with a ping of
  350 ms and no losses, 11 MB took 5 seconds. A line that loses packets gains less. Copying from the
  Mac to a server is as before: there the server asks for the pieces.
- **Copying something else no longer stops such a download.** Text, a screenshot or other files copied
  on the Mac, or on the same server, used to end it with "The server did not send the file" or
  "The server clipboard changed". The server is now asked to keep the files until they are here. When
  they are, they take their place on the Mac clipboard, as before; files copied on the server meanwhile
  come next. A server that can't keep them is told of a copy on the Mac after the download.
- The log says how long a copy from an RDP server took (from 1 MB), or why it failed and how much had
  come. No file names.
- **SFTP: a large file (from 8 MB) goes by up to four connections at once**, both ways, if it takes
  longer than a second. A server that allows fewer is used with those it allows. An upload that breaks
  off leaves the beginning of the file, never one of the full size.
- **The notice about locked dragging** offers "Allow for 10 Minutes" and "Allow for 1 Hour", and has a
  cross to close it. The lock is switched off in Settings → Appearance → Order, or by a right click on
  the empty part of the list.
- The text of a beta names the FreeRDP and OpenSSL versions that are really in it.

Not checked on a Mac or on a Windows server.

## 1.2-beta10

- **Settings → Appearance → Icons: "A double click on an icon opens the properties"** can be switched
  off. The icon is then like the name: a double click connects, and one click opens nothing.
- **Dragging is locked, and a row is dragged twice within 30 seconds:** a notice beside the row says so
  and offers to allow dragging for 10 minutes or to switch the lock off. After the 10 minutes, or a
  start of the app, the lock holds again; Settings show until when dragging is allowed, with "Lock
  Now". One attempt alone still does nothing.
- Settings → General no longer has "Show or Hide Home"; it is in the View menu (⌃⌘H).
- **Backups made before an update count with all the others again** ("Keep" in Settings), as up to
  1.2-beta2. They were kept apart, the last 3.

Not checked on a Mac: the first three.

## 1.2-beta9

- **After "Edit…" opened from an icon in the list is closed, the list selects the connection of the
  tab on screen again**, together with the keyboard going back to the tab. The row just looked at used
  to stay selected, in grey. Folders above the connection open and the list scrolls to it, as when
  the tab is chosen. On Home the row stays selected.

Not checked on a Mac.

## 1.2-beta8

- **RDP tabs in the background keep their picture, as before 1.2-beta5.** Orkestro no longer asks the
  server to stop sending it: Windows then stopped drawing the session, and on the way back to the
  tab its screen was put together anew, flickering, for a second or two. A tab that can't be seen is
  still not drawn on the Mac; its picture is kept up to date and is there at once.
- **An RDP connection that goes silent is noticed in about 30 seconds** (the server lost its power,
  the way to it broke behind the router, while the network and the VPN look connected). It took
  minutes, and the tab stood still. The tab then brings the session back, as after any other drop.
  A shorter pause of the network is survived, as before.

Checked against a test server (FreeRDP's own, on Linux): a cut line is noticed after 30 seconds, a
pause of 20 seconds is survived. Not checked on a Mac: both.

## 1.2-beta7

- **A double click on an icon in the list opens "Edit…" on every row.** In 1.2-beta6 it only
  selected a row that was not selected before.
- **After "Edit…" is closed the keyboard goes back to the tab** you were working in (RDP, SSH,
  files), when it was opened from the row's icon. The tab had to be clicked first; what was typed
  before that went to the list. Opened with ⌘O in the list, the keyboard stays there.
- The log says which version of Orkestro was started, and on which macOS.

Not checked on a Mac: all three.

## 1.2-beta6

- **A dropped RDP session is brought back by its tab** ("Restoring the connection…"), as in the
  Windows version: up to 5 attempts, one every 5 seconds, with the same login. The server puts you
  back into the session you left open.
- **The VPN is off, or there is no network: the tabs wait**, for up to 10 minutes, and connect as
  soon as it is back. Orkestro does not dial the VPN by itself: press Reconnect on one tab, or
  connect the VPN in any other way, and the other tabs follow. The time the Mac sleeps does not
  count.
- Cancel on the tab ends the waiting, Reconnect connects at once and brings the VPN up. There are no
  attempts after a logoff, an administrator's disconnect, a logon from another computer or the idle
  limit, and none after the server has refused the login: the account would be locked. After a wrong
  password the tab offers "Enter Password…".
- Meanwhile the tab is grey and the server is not shown as connected in the list.
- **The list of connections: a double click on an icon opens "Edit…"**, on any row, connections and
  folders alike; it used to connect. The tab on screen stays: one click on the icon of a connected
  server now only selects it. The name works as before (one click goes to the tab, two connect).
- **Large pictures on the clipboard** no longer stop the window for a moment: they are converted in
  the background, and one copied on the Mac only when it is pasted on a server.
- RDP: cursors the server no longer needs are removed from memory.

SSH and file tabs keep their Reconnect button.

Not checked on a Mac: all of it. What the RDP helper reports when a connection breaks was checked
against a test server (FreeRDP's own), not against Windows.

## 1.2-beta5

- **RDP tabs that can't be seen get no picture** (battery, network). Ten seconds after you leave a
  tab, minimize the window or hide Orkestro, the server stops sending the picture; the session, its
  sound and the clipboard go on. Back on the tab, the last picture is there at once and the server
  sends the present one. Up to now every open tab was received and drawn all the time.
- **VPNs are looked at when macOS says that the network has changed**, and once a minute to be safe,
  instead of every 3 seconds (15 behind other programs). A VPN that drops while the window is
  minimized is now noticed too.
- **The list of connections: the icon of the selected row opens "Edit…"**, connections and folders
  alike. Under the pointer it turns into an "i". The pencil at the row's end is gone. A double click
  on the icon of a row that is not selected connects, as before.

Not checked on a Mac: all three. The stop of the picture was checked against a test server
(FreeRDP's own), not against Windows.

## 1.2-beta4

- **Questions no longer stop the picture.** While "Switch the VPN to…?", "Orkestro … is ready to
  install" or another question about an update was open, RDP pictures and terminals stood still in
  every tab until it was answered.
- **SSH, output without a pause** (`cat` of a large file, a fast log): Ctrl+C and other keys reach
  the server at once, and the output ends soon after. Keys used to wait for a pause in the output,
  and the text already received, however much, ran on after Ctrl+C. Orkestro now takes no more
  from the server than the terminal shows.
- SSH: output that arrived while a key was being sent could stay unseen until the next output, up
  to ten seconds; a very long paste into a program that writes it back could stop halfway.
- **The terminal's colours** follow macOS when it switches between light and dark by itself. They
  changed only with the next change of a setting.
- **An update put off with Later** is installed when Orkestro is closed and Orkestro stays closed;
  it used to open again by itself. After Restart it opens, as before.

Not checked on a Mac: the pictures behind a question, Ctrl+C in a fast output, the terminal's
colours at the switch, Later.

## 1.2-beta3

- **Files edited on a server (SFTP, FTP): no save is lost without a word.**
  - After a dropped connection and Reconnect, saves in the editor go to the server again. They
    stopped going, and nothing said so. A save made while there was no connection is sent once
    the tab is connected.
  - A save that did not reach the server is told: a notice in the window that stays until the
    save arrives, and a notice of macOS while another program is in front.
  - Closing a tab asks first when files are still being transferred or a save is not on the
    server yet. The question at quitting names them too.
- **Backups and the update check** no longer wait for a start of the app: both are looked at every
  hour and after a wake, so an app that stays open for weeks has its daily backups.
- **Backups made before an update are kept apart** (the last 3): several betas in a day no longer
  push out the daily ones. "Keep" in Settings counts all the others.
- **File names with "й", "ё", "é":** sent from a Mac to a server (SFTP, FTP, RDP) with whole
  characters, as other systems write them. "Replace" on a Linux server could make a second file
  with a name that looks the same. A file the server already has keeps its name there.
- **Restoring a backup from another computer** keeps this Mac's documentation folders, download
  folder and editor. Where none is chosen here, those of the backup are taken if they exist.
- RDP: with the cards for copied files turned off, the bar after Download stayed at 0 %; and a
  Download card could stay for good when an earlier card went away under the pointer.

Not checked on a Mac: the notices and questions for edited files, the hourly look and the one
after a wake, names copied into an RDP session, the bar after Download.

## 1.2-beta2

- Edit in the tree: the pencil is on the selected row only (under the pointer, as in 1.2-beta1,
  it made the tree restless), and a click on it opens Edit at once — it waited about half a
  second, as long as a double click on the row may take.

Not checked on a Mac: the pencil on the selected row, how fast Edit opens.

## 1.2-beta1

- **RDP, files copied on a server above the size that is downloaded at once:** the card with
  Download and Not Needed no longer stays until a button is pressed.
  - It goes by itself after 10 seconds, as Not Needed; while the pointer is over it, the
    seconds don't count.
  - It goes sooner when it is no longer what was copied last: the same server copied something
    else, or something was copied on the Mac.
  - It has a cross in its corner, which is Not Needed too.
  - Download turns it into the download's card at once.
- **Edit in the tree:** the pointer over a connection or a folder shows the toolbar's pencil at
  the row's end; a click opens Edit.

Not checked on a Mac: the card's countdown and its pause under the pointer, the pencil in the tree.

## 1.1-beta10

- Copy Address in the tree's menu copies "address:port" when the port is not the usual one of
  that kind of connection (RDP 3389, SSH and SFTP 22, FTP 21, FTP with implicit TLS 990), and the
  address alone when it is. An IPv6 address with a port goes in brackets: `[2001:db8::5]:3390`.
  The copy button beside the address in a connection's properties still copies the address alone.
- SSH: "Connect Again (New Session)" in the menu is now "Connect (New Session)".

## 1.1-beta9

- **A connection's right-click menu in the tree, in a new order:** Copy Username, Copy Password
  and the new **Copy Address**; then Connect, Connect As… and the rest of connecting (Connect
  With for RDP; Another Session and Open SFTP for SSH); Rename and Duplicate; Delete; and last
  Open Documentation (when turned on) and Edit…. The same for every kind of connection.
- Copy Address copies the address as written in the connection, without the port.
- A folder's menu: Edit… is last, after Delete.
- A tab's right-click menu no longer has Copy Username, Copy Password and Edit… — it keeps what
  is about the session: Reconnect, Send Ctrl+Alt+Del (RDP), Open SFTP (SSH), Info (RDP), Close.

Not checked on a Mac: the menus.

## 1.1-beta8

- Open Documentation writes a short line to the log: the result and the time
  (`docs: 1 file(s) by the password, 0.11 s`); files of a cloud folder skipped as not downloaded
  are added only when there are any. The long line was for the speed measurements.

## 1.1-beta7

- Settings → General → Documentation: "File types" is a row with the value and "Change…" (a
  small window with the field) — the field in the Settings window took the cursor every time
  the window opened.
- Open Documentation reads files up to 1 MB (it was 256 KB): with the search kept to the chosen
  file types a larger limit costs next to nothing.
- The password is in one file only, that file does not have the server's address, and other
  files do: a list — that file first ("password only"), then the files with the address —
  instead of opening that file at once. It still opens at once when it has the address too, or
  when no file has the address.

Not checked on a Mac: the "File types" row and its window.

## 1.1-beta6

- **Open Documentation, file types:** Settings → General → Documentation has "File types",
  `txt, md` out of the box: only files of these types are searched. Others are added there,
  separated by commas; an empty field means every text file, as before. Configuration files,
  logs and scripts that happen to hold a shared password or an address no longer fill the list.
- Several files, and none holds both the password and the address: the files with the password
  come first in the list, then the files with the address (it was the other way round).

Not checked on a Mac: the "File types" field.

## 1.1-beta5

- **Open Documentation, the address:**
  - The server's address counts in a file's path too — the names of the file and of its folders —
    not only in its text (folders named by their servers' addresses).
  - The password is in several files and none of them has the address (one password written
    down for several servers): the files with the address among all the others are found too
    and come first in the list, the files with the password alone after them. Before, only the
    files with the password were shown.
  - Each row of the list says what of the server the file holds: "password and address",
    "address" or "password only".
- **Quicker:** the folders are read directly, the folders of one depth on all cores, and a file
  is asked for its size only when its type may be text. The walk through the folders was nearly
  all of a search (0.77 s of 0.85 s for 11 108 files). Folders that are packages are told by
  their type (.app, .rtfd, .bundle and the like) and are not entered.

Not checked on a Mac: the speed of the new walk, the marks in the list.

## 1.1-beta4

- **Open Documentation, several files fit:** a list with all of them in sight instead of a
  pop-up button showing one. Each row has the file's name and, under it, its folder and the day
  it was changed; the file changed last is first. A double click or Return opens the chosen file
  and closes the window, Escape closes it. A long folder path loses its start, not its end.
- "Looking for the documentation…" shows after a quarter of a second (it was half a second).
- Files larger than 256 KB are not read (it was 512 KB).
- The walk through the folders does less per file, and the log's line tells the walk's time
  from the reading's, with the number of all files met (1.1-beta3: about 1 second for 5388 text
  files in a cloud folder, where 1.1-beta2 took 5).

Not checked on a Mac: the list window, its double click and keys.

## 1.1-beta3

- **Open Documentation is quick now** (it took about 5 seconds on some 3000 files). The files
  are read on all cores, each once and only in its own encoding; the address is looked for only
  where it is needed (in the files that hold the password, or everywhere when none does); PDFs,
  pictures, archives, office files, video and the like are not read at all; files larger than
  512 KB are not read (it was 5 MB). The folders are still searched anew every time.
- A file of a cloud folder that is not downloaded to this Mac is skipped, not downloaded.
- A search longer than half a second shows "Looking for the documentation…".
- The log gets a line per search: how many text files and megabytes were read and in how many
  seconds (no password, no file names).

Not checked on a Mac: the speed itself, the notice, skipping of files that are not downloaded.

## 1.1-beta2

- **Open Documentation:** Settings → General → Documentation, off out of the box. Turned on, it
  takes one or more folders, and a connection's right-click menu gets "Open Documentation" as
  its first item, above "Edit…". It finds the notes file of that server in the folders and their
  subfolders and opens it in the program macOS has for it (a text file without one opens in
  TextEdit).
  - The file is looked for by the server's saved password. Several files hold it: those of them
    that also hold the server's address. Still several: a list to choose from.
  - No saved password, or no file holds it: by the address alone. The address is found as a
    whole and in any case of letters: 10.0.0.1 is not found in 10.0.0.15.
  - Any character may be in the password (`#`, `@`, `$`, quotes, spaces): it is compared exactly.
    Text files of any name up to 5 MB are read, in UTF-8, UTF-16 and Windows-1251.
  - The folders are searched anew every time, nothing is kept between searches; the password is
    not written to the log or shown anywhere.
- The check build on GitHub's macOS 26 machine is started by hand before a release for everyone,
  no longer by every push (betas build on the owner's Mac alone).

Not checked on a Mac: the Documentation section, the menu item, the list of several files,
whether macOS asks for access to the folders.

## 1.1-beta1

- **Backup from another place:** Settings → Backups, the first row of the list: "Restore from
  File…" takes an .orkestro file from another folder or from another computer (a backup or a
  connections file) and restores it as a backup is restored: the current file is backed up
  first, the passwords inside are re-encrypted with this file's password, this Mac's settings
  stay. The file opens with the current password, the password files of this backup folder, the
  password files lying beside the chosen file (a backup folder copied from another computer),
  or the password asked for. The chosen file and its folder are only read: nothing there
  changes, nothing of it is copied into the backup folder, and its password is kept nowhere.
- Right-click on the empty space of the list: "Lock dragging" (with a check mark while it is on),
  the same setting as Settings → Order.
- Every push to main is also built on GitHub's macOS 26 machine as a check, the same build as a
  release for everyone; a release is started only after that check is green.

Not checked on a Mac: the menu item, the restore from a file.

## 0.96

- Properties windows: the fields are AppKit's own text fields now, so their text is on the left
  whatever the system form around them does (in 0.94 – 0.95 it stood on the right; the form
  ignores the usual alignment setting, and how it treats a field may differ between versions of
  macOS). Return in a field is Save, Esc is Cancel, the name takes the keyboard when the window
  opens.
- The connection window is 560 pt tall again.

Not checked on a Mac: the new fields (typing, Return, Esc, Tab, the accent ring, show / hide
password, the port and address fields).

## 0.95

- Properties windows: the text in the fields is on the left again (0.94 put it on the right).
- The folder window is taller (450 pt) so the RDP card is no longer cut off; the connection window
  is taller (630 pt) so RDP's "Login" tab fits without scrolling; no extra gap above the cards.

Not checked on a Mac: everything above.

## 0.94

- **Update:** the notice shows how far the download has got ("12.4 of 31.9 MB (39%)") with a bar,
  then "Checking and preparing…" while the SHA-256 is checked and the app unpacked; the Dock icon
  shows the same bar (as for file transfers; Settings → Notifications → the Dock bar).
- **Settings:** a hint now sits under its item, in the same row, without a line between them
  (as "Picture scale" and the properties windows). A hint about a whole section (Updates, the
  password, Backups, the VPN and Files tabs) stands under the section's title, above its card.
- **Properties of connections and folders:** the cards are the system's, as in Settings: the same
  grey, lines and corners (they were a grey of our own, #F2F2F4 with an outline, in both themes).
- Hints are the system's 11 pt in both Settings and the properties windows (Settings had 10 pt).

Not checked on a Mac: everything above.

## 0.93

- **Import and VPN** (the same rule as the Windows app): importing a shared file or an .rdm never
  changes the VPN of folders and connections already in the tree. New ones take the file's VPN
  only when this Mac has a VPN of that name (case ignored, written as macOS names it); otherwise a
  new folder follows the folder above and a new connection goes "as its folder". "No VPN" comes
  over as it is. The import window lists the file's VPNs that this Mac doesn't have.
- Settings → Tabs → Color and Background → Color: "Like classic macOS" is now "Classic macOS",
  and a hint says the colors go from the lightest to the darkest.
- Release for everyone: when GitHub drops its build for want of a free macOS machine, the build is
  started again by itself (right after, and every 15 minutes).

Not checked on a Mac: the VPN line in the import window, the hints.

## 0.92

- **Update** no longer hangs after "Restart": in 0.90 – 0.91 the app began to quit and waited
  for itself for good (the restart was asked from a task that the quitting then waited behind).
  The swap now runs as a job of its own, writes what it does to
  `~/Library/Logs/Orkestro/update.log`, and opens the old app again if anything fails.
  0.92 is installed by hand once more; Update works from 0.92 on.

Not checked on a Mac: Update and Restart.

## 0.91

- The old name is gone from the inside too: the build, the entry point, the threads, the window's
  remembered frame (the window opens in the middle of the screen once), the build's test files.
- The one-time copy from the Orkestro X folders is gone: 0.90 has done it. Those folders
  (`~/Documents/Orkestro X`, `~/Library/Application Support/Orkestro X`) can be deleted by hand.

Not checked on a Mac: the build under its new name.

## 0.90

- **Orkestro X is now Orkestro.** The app, its menus and the .dmg carry the new name; the
  connections, backups and keys move to `~/Documents/Orkestro` and
  `~/Library/Application Support/Orkestro`: on the first start 0.90 copies them once from the
  Orkestro X folders (those stay as they are). After installing, delete "Orkestro X" from
  Applications. The offer to bring connections over from the old Electron Orkestro is gone.
- **Update from the app:** "Update" downloads the new version, checks its SHA-256 against the
  release and installs it when Orkestro restarts. Where that can't be done, the download page
  opens, as before.
- **Enter Password…** after a wrong password: the login window again (the user filled in, the
  password empty); what you type stays with that tab and is not saved. A double click on such a
  server in the tree asks for the password too instead of sending the wrong one again.
- Backups made one right after another no longer replace each other.
- Tabs → "Colors" is now "Color".
- The tabs' widths are worked out in the core of the app and checked by tests.

Not checked on a Mac: the new name and the copy of the data, Update (the first real one goes
from 0.90 to the next version), Enter Password.

## 1.0

Orkestro — a native macOS connection manager for Remote Desktop, SSH and FTP/SFTP. The first
release for everyone.

- **Remote Desktop** on FreeRDP 3 in a sandboxed helper: NLA, certificates, clipboard with files
  in both directions, sound, Retina resolution, picture scale, graphics modes.
- **SSH** terminal; **files** over SFTP, FTPS and FTP with drag and drop.
- **VPN without a separate client:** the VPN connections set up in macOS are set once on a folder;
  Orkestro connects the right one before a session and disconnects it after the last tab.
- Connection tree with folders and search, sessions in tabs; a look you can set almost to the
  last detail.
- Passwords encrypted (AES-256-GCM, Argon2id); backups; `.orkestro-share` files to share
  connections with Orkestro for Windows; Remote Desktop Manager import and export.
- Updates itself.

**Installing:** open the .dmg and drag Orkestro to Applications. The app is not signed by Apple
yet, so the first time macOS refuses to open it: open System Settings → Privacy & Security and
click "Open Anyway". Later versions install themselves (Update).

## 0.89

- **Tabs → Style** is named Flat, Cards and Capsules (were Flat, Square and Rounded).
- **Colours of the tabs and the background:** White comes first; Light grey became Like classic
  macOS — the window background of earlier macOS, #ECECEC; Custom is gone (a saved Custom is the
  default set now). The Outline item is gone: the active tab's outline is always the lighter grey.
- **Icons → Color:** your own colour, once chosen, sits inside a dashed ring, so it shows it is
  yours and can be changed.
- The hints about the company and about the toolbar are inside their cards, under their items.
- New files start with: blue icons, Compact tabs, tabs Like macOS tabs, background Like menus,
  and the toolbar Settings, Collapse All, Edit, Copy Username, Copy Password. Existing files keep
  their settings.

Not checked on a Mac: the Settings window, the custom colour's ring.

## 0.88

- **Tabs that don't fit:** the longest give way first, down to one common width, the short ones
  untouched until that width reaches them; then all are of one width, down to the icon (the full
  name stays in the tooltip). When even that doesn't fit, arrows ‹ › appear on both sides; the
  strip still scrolls to the chosen tab by itself.
- A name that fits is never cut any more: 0.87 rounded the tabs' widths down and cut names short
  with room to spare ("Gl…me" with only Home open).
- Tab names and icons are the label colour in every style (Square and Rounded had grey names);
  grey is left for an ended session. The active tab's icon is the label colour too, not the
  tree's icon colour, and the connecting arc is grey, as macOS's own spinner.
- The highlight under a tab's close button is round.
- Double-clicking a server in the tree whose tab has ended connects it again in that tab, as its
  Reconnect button; a live tab of the server is only brought forward, as before.

Not checked on a Mac: everything above.

## 0.87

- **Tabs shrink when they don't fit**, as in Orkestro: each gives up its share of the missing
  width in proportion to its own, the middle of its name turning into "…", down to the icon;
  only then the strip scrolls. Since 0.18 tabs never shrank and the ones that didn't fit were
  hidden past the VPN indicator.
- The strip scrolls to the chosen tab by itself: a new tab, opened at the end, is always in sight.
- **Square and Rounded styles:** the active tab fills the row's whole height (no 2-pt gap above
  and below).

Not checked on a Mac: shrinking with many tabs, scrolling to the chosen tab, dragging tabs, the
active tab's shape.

## 0.86

- The line under the tab bar is darker (#BCBCC0 instead of the system's #DFDFDF), in the light
  theme, for every tab style.

Not checked on a Mac: the line.

## 0.85

- **Tabs, Square and Rounded styles:** no grey bar any more — the whole row has the colour
  chosen under Colors, as with Flat; the active tab is a shape 2 pt inside the row (small
  corners or a capsule) with its outline.
- **Tabs → Colors** is one setting for all three styles (the row and the active tab); the
  separate bar colour of Square and Rounded is gone.

Not checked on a Mac: the row and the active tab in both styles and sizes.

## 0.84

- **Tabs, Square and Rounded styles:** the grey bar reaches the end of the row, the VPN
  indicator inside it on the right; the tabs keep the width of their names; a separator follows
  the last tab (none next to the active tab or the one under the pointer).

Not checked on a Mac: the bar's length, the indicator inside it, many tabs scrolled.

## 0.83

- **Tabs → Outline** (Square and Rounded styles): the active tab's outline in one of three
  greys, all lighter than in 0.82 — "A step lighter", "Lighter" (default), "Lightest".
- The macOS Colors window is shared by every colour row of Settings: the row that used it before
  no longer receives the start colour of the next one (a colour could end up in the wrong
  setting, e.g. the icons' own colour).

Not checked on a Mac: the Outline item and the outline's look, the colour rows.

## 0.82

- **The Orkestro X menu as in every Mac app:** About Orkestro X first, then Settings… and Check
  for Updates…, Services, Hide, Quit. About is no longer in the Help menu.
- **Tabs, Square and Rounded styles:** the active tab fills the whole height of the grey bar,
  with the bar's corners, and has a thin grey outline (light theme), in both sizes.

Not checked on a Mac: the menu, the active tab's shape and outline.

## 0.81

- **Settings → Appearance → Background → Color** (new section, before Toolbar): the background
  of Home, the connecting screen, "Session ended" and the screen without tabs, whatever the tab
  style. The same greys as the tabs' colours and "Custom"; "Like Finder" by default.
- **Tabs → Colors** now depends on the style: Flat — only the tab strip (and the active tab);
  Square and Rounded — the grey bar. The "Capsule color" item is gone. Each keeps its own
  choice: "Like Finder" for Flat, "Like macOS tabs" for the bar by default.
- The temporary "Icon size" item of the toolbar is gone; the icons are 17 pt, as before 0.78.

Not checked on a Mac: the Background section, the Colors item per style, the screen without tabs.

## 0.80

- **Tabs: three styles, each the same in both sizes.** Settings → Appearance → Tabs → Style:
  - **Flat** (new name of the regular size's "Square"): tabs over the row's whole height, the
    active one white with a thin line on each side. A file that had "Square" gets "Flat" — the
    tabs look as before.
  - **Square**: all tabs in one grey bar with small corners, the active tab a white shape
    inside it.
  - **Rounded**: all tabs in one grey capsule, the active tab a white capsule inside it.
- **"Size" changes only the row's height**: Regular 40 pt, Compact the height of a plain title
  bar. The grey bar fills the row less 2 pt above, below and on the left (36 pt in Regular,
  28 pt in Compact). Choosing a size no longer changes the style or the colours.
- **Company label:** in the corner in Regular (all styles), after the name in Compact.
- **Colors** is shown for every style. Flat: the tab strip and the active tab, as before.
  Square and Rounded: the row is white, as Finder's; Colors gives the background of Home, the
  connecting screen and "Session ended" (they were white with these styles) and the active
  tab. New item **Capsule color** for Square and Rounded: the same choices, "Like macOS tabs"
  (E8E8E8) by default. "Like Finder (compact)" is gone; a file that had it gets "Like Finder",
  which is also the default of a new file.
- Square and Rounded: the other tabs' names are grey in both sizes, as Finder's.

Not checked on a Mac: the three styles in both sizes, the new settings items.

## 0.79

- **RDP: no white screen before the remote desktop.** FreeRDP fills a new screen buffer with
  white, and the RDP helper sent that blank buffer as a picture twice: just before "connected"
  and when the server started its graphics. The helper now sends only what the server draws; a
  new desktop size only tells the app the size (the app starts that frame black).
- **RDP: the connecting screen stays until the server's first picture** (about half a second
  longer than in 0.78), then the server's screens follow at once.

Not checked on a Mac: the RDP connecting sequence; resizing the window of an RDP tab (a black
flash at most, where 0.78 could flash white).

## 0.78

- **Settings → Appearance → Toolbar → Icon size**, for a while: 13 to 17 pt (17 as before), to
  pick the size that suits the compact tabs. Once chosen, that size becomes the compact size's
  own and the item goes again.
- **RDP: code from 0.75 – 0.76 that no longer changed anything is removed.** With the black
  background behind the remote picture, holding the connecting screen until the server's first
  picture made no visible difference (the server itself first draws black), and the black
  backgrounds of the picture's own layers repeated the tab's. The connecting screen goes away
  when the server says "connected", as up to 0.74; behind the picture it stays black.

Not checked on a Mac: the icon size item.

## 0.77

- **Settings → Appearance → Tabs: "Size" is the first item.**
- **Compact size brings the rounded style and Finder's compact colours.** "Colors" is hidden
  in the compact size; "Style" stays and can be changed. Going back to "Regular" brings back
  the style chosen before "Compact" and the "Like Finder" colours. "Like Finder (compact)" is no
  longer in the list in the regular size.
- **Compact size: the company follows the tab's name in grey** ("Terminal Admin · Acme"); the
  small label in the tab's corner overlapped the name in the 32-pt row. The regular size keeps
  the corner label.

Not checked on a Mac: the settings items, the company after the name.

## 0.76

- **Compact tabs: clicks work again.** In 0.75 the compact row was drawn over the window's
  content, where macOS 26 takes the left clicks of such views under the title bar (only the
  right-click menu worked). The row is in the title bar again, as in the regular size; without
  a toolbar the title bar is as tall as macOS makes it (it can't be made taller from there), and
  the capsule fits it: 28 pt where the row allows, otherwise a little lower, with the same gap
  above, below and on the left.
- **The compact capsule ends at the last tab.**
- **RDP: the connecting screen stays until the server's own first picture.** The helper sends
  an empty picture after every new desktop size (one just before "connected"); 0.75 took that
  for the first picture. If no picture comes in 5 seconds, the session is shown anyway.
- **The RDP tab is black behind the remote picture**, also around a picture of another size (it
  was the window's colour, white).

Not checked on a Mac: the compact row's height and clicks, the RDP connecting screen.

## 0.75

- **Tabs can be compact.** Settings → Appearance → Tabs has a new item, "Size":
  - **Regular** (the default): as before.
  - **Compact**: the row with the toolbar icons and the tabs is 34 pt instead of 40, so the
    tabs' content gets more of the screen. The tabs sit in one grey capsule, the active tab a
    white capsule inside it, short lines between the others, smaller grey names — as the tabs
    of Finder and TextEdit (measured on macOS 26). The window buttons stay where macOS puts
    them.
  Choosing "Compact" also picks the new colour set "Like Finder (compact)"; going back to
  "Regular" picks "Like Finder". "Style" and "Colors" go on working in both sizes.
- **RDP: no white flashes before the remote picture.** The connecting screen stays until the
  server's first picture (it went away when the server said "connected", about half a second
  earlier, and the empty view showed white). Under the picture it is black, not the window's
  colour, and a new remote size is drawn at once.

Not checked on a Mac: the compact row (clicks and drags at the very top, the window buttons,
full screen, switching the size while the window is open), the RDP connecting screen.

## 0.74

- **The active tab's side lines are the grey of the long line under the tabs** on every colour
  set (they were darker in 0.73). Rounded tabs: the outline too.
- **No double line at the left of the first tab:** next to the sidebar the tab has no left line
  of its own, the sidebar's border is there.
- **"Letter spacing" is gone** from Settings → Appearance; the tree always uses the normal spacing.

Not checked on a Mac: the lines' grey, the first tab's left edge.

## 0.73

- **New tab colour sets (light theme), lightest first:** "Like menus", "Like Finder",
  "Light grey", "Like macOS tabs" (the default, the strip of 0.72's "Grey strip") and "Custom".
  The active tab is white in all of them. "As in the system", "Blue tab" and "Dark grey strip"
  are gone: a file that had one of them gets "Like macOS tabs".
- **The active tab has a thin grey line on each side** (rounded tabs: an outline round the
  capsule), so a white tab shows on the lightest strips too. The blue line and the blue tint of
  0.58 – 0.72 are gone.
- **The screens a tab shows before and after a session take the strip's colour:** connecting
  (the VPN and the server steps), "Session ended" and Home. They were always a light blue-grey.

The dark theme is unchanged.

Not checked on a Mac: the sets, the lines, the screens' colour.

## 0.72

- **Tab colours can be chosen (light theme).** Settings → Appearance → Tabs has a new item,
  "Colors", under "Style":
  - **Grey strip** (the default): a grey strip with a white active tab, the look of 0.57.
  - **Light grey strip** and **Dark grey strip**: the same with a lighter or a darker strip.
  - **As in the system**: the strip in the system's window colour, the active tab grey.
  - **Blue tab**: the look of 0.58 – 0.71, the active tab tinted with the accent colour, with
    the line under a square tab and the outline round a rounded one.
  - **Custom**: two more items, "Tab strip" and "Active tab", each opens the Colors window.

  Only "Blue tab" has the accent line and outline. Tab names stay black whatever the colours.
  After the update the tabs look like "Grey strip"; the style (square or rounded) stays as it
  was. The dark theme is unchanged.

Not checked on a Mac: the shades of every set, the two colour items.

## 0.71

- **RDP: why the server closed the session.** When a working session is closed by the server,
  the tab says why under "Session ended": somebody logged on with this account from another
  computer, the session was disconnected or logged off on the server, the idle or the time
  limit, no memory, licences. When you log off yourself nothing is added. A VPN that went
  down is still told as before.
- **The app icon is dark in both of the system's icon styles again**, as before 0.69.

Not checked on a Mac: the reasons (which one the server sends in which case), the icon.

## 0.70

Three things about the default password of 0.69, as the Windows version does them.

- **The new password is written down before anything is re-encrypted with it.** Had the change
  from the old default password stopped half-way (the backups done, the connections file not —
  a full disk, say), the password of those backups was saved nowhere. The next start goes on
  with the same password.
- **Another default password under this Mac's name is kept.** A password file left by an
  earlier installation on a Mac of the same name is renamed to "…-2.txt" instead of being
  overwritten: its backups need it.
- **Backups made in the standard folder while the chosen one was away** move back when the app
  starts, not only before the next backup.

## 0.69

**A default password of its own for every connections file**

- The one default password everybody knew (0.61 – 0.68) is gone. Out of the box the app makes a
  password for each connections file. Its key is kept on this Mac, so nothing is asked, and the
  password lies as a text file among the backups — `Connections-password-<computer>.txt`, only
  the password in it — so that losing this Mac's folder loses nothing. Whoever has the backup
  folder can open everything; your own password is what protects from that.
- At the first start of this version a file with the old default password gets its new one,
  with its backups (a backup is made first; nothing is asked). Other programs that open the
  same file will ask for the password: it is in the text file.
- The password file is looked at on every start and before every backup, and written again when
  it is missing or was changed. It moves wherever the backups move.
- Settings → Security shows "Master Password: Default" or "Master Password: Your Own". "Back to
  the Default Password" is gone: your own password can only be changed. After "Set My Password…"
  a window offers to copy the earlier password once (backups copied elsewhere open with it).
- Restoring a backup no longer changes the file's password: the backup comes back re-encrypted
  with the password the file has. A backup locked by a password the app does not know asks for it.
- Choosing a backup folder that already holds backups warns that "Keep: the last N" counts them
  together with yours.

**Smaller things**

- Renaming in the tree: the caret could not be seen (accent on accent). The row looks like a text
  field while its name is edited.
- The app icon follows the system's icon style: orange with white rings by default, dark with
  orange rings in the dark style.
- The example in Settings → Appearance → Tabs reads "Company (AB-03)".

Not checked on a Mac: the Security section and its windows, the row while renaming (both
themes), the two looks of the icon.

## 0.68

- **"Connect As…"** in the tree's right-click menu, after "Connect", for every kind of
  connection: a tab of its own that asks for the user name and the password and uses nothing
  saved. The window is empty (for RDP the domain is filled in when the connection keeps it in
  its own field). What is typed lives in that tab only; "Reconnect" goes with it. The tab is
  named with the user: "Server (user9)". SFTP opened from such an SSH tab, and a terminal opened
  from such a file tab, go as the same user.
- **The log file starts over past 5 MB while the app runs**, not only when it starts (the app may
  run for months). Nothing runs in the background for it: the size is counted as lines are
  written.

Not checked on a Mac: "Connect As…" (the window, the tab's name).

## 0.67

- **"Connect With" brings the connection's VPN up** when it is down (a notice at the bottom
  right while it does), then opens the program. The app does not follow the other program: the
  VPN stays up until you turn it off — or until the last tab of this app that uses it closes.
- **"Send Ctrl+Alt+Del" in an RDP tab's right-click menu**, after "Reconnect": it goes to that
  tab, also when another one is in front. "Connection Info" moved below the separator.
- **"Keep the last N" backups counts every backup.** Those made before a new version and before
  a restore used to be counted apart (five more), so the list could hold N + 5. The first backup
  made by this version removes the ones beyond N. A backup that is being restored is not removed.
- Backups made before a new version and before a restore followed "7" whatever Settings said;
  they follow the setting now.

Not checked on a Mac: the VPN notice, the tab's menu.

## 0.66

- The menu item of 0.65 for opening an RDP connection in another program is called
  **"Connect With"** (it was "Open In"), to go with "Connect" above it.

## 0.65

- **"Open In" for an RDP connection** (right-click in the tree, after "Connect"): the programs
  macOS has for .rdp files — Windows App, say — with the default one first, and "Other…". The
  program gets the address and the port only. The VPN is not touched: bring it up yourself.
- **"Edit…" in a tab's right-click menu**, third, between separators: the connection's
  properties, as in the tree.

Not checked on a Mac: the list of programs, and what the other program does with the file
(connects at once, or shows a window of its own first).

## 0.64

- **The backup folder can be chosen**: Settings → Security → Backups → Folder → "Change…". The
  backups there are so far move into the chosen folder. Only the app's own backup files are
  moved or, when old ones are thrown away, deleted: anything else in the folder is left alone.
- **When the chosen folder is not there** (a disk that is not plugged in, a network folder),
  backups go to the standard folder, so that none is missed, and Settings says so. Once the
  folder is back they are moved into it.
- The helpers' sandboxes hide the chosen folder as they hide the standard one.

Not checked on a Mac: the folder row and the system's folder window in Settings.

## 0.63

Nothing new to see. The app reads what the RDP helper sends (and both helpers' logs) on threads
of its own, as it has read the SSH and file helper since 0.52. The earlier way crashed the tests
on Linux once, inside the system's library.

Not checked on a Mac: an RDP session (connecting, the picture, the clipboard, closing the tab).

## 0.62

- **Saved passwords were lost after the file's password was changed** (set, changed, or put back
  to the default one) without restarting the app: the next save wrote the connections as they
  were read before the change, and nothing opened their passwords any more. The connections are
  now read again right after the change. The mistake is older than 0.61. Passwords lost this
  way come back by restoring a backup made before the change (Settings → Security).
- **The file is never written with a password its key does not open**: the save is refused and
  says so, and the file stays as it was.
- **A backup made of a file spoilt that way** no longer stops a change of the password ("The
  operation couldn't be completed. CryptoKitError 3"): it is left as it is and shown as damaged.

## 0.61

The connections file always has a password now, and the app no longer asks for it at every start.

- **A password out of the box.** A new file is locked by the default password, `cloudforest`,
  instead of a key kept only on this Mac (a key that was lost with its folder took the file and
  every backup with it). The file and the backups open on any Mac. Everybody knows the default
  password: Settings → Security says so and offers "Set My Password".
- **A file without a password gets the default one** at the first start of this version, with
  every backup its keys open; the key file is then removed. Nothing is asked. A backup is made
  first.
- **This Mac remembers your own password** (Settings → Security → "Remember the password on this
  Mac", on by default): a copy of the password's key, not the password. When the copy is gone or
  is of another password — another Mac, the folder removed — the app asks for the password once,
  says why, and remembers it again. Off: the password is asked at every start.
- **"Back to the Default Password"** takes the place of turning the master password off; it asks
  for the current password, as before.
- **An export with passwords** asks for the password again only with your own password and
  "Remember" off.

Not checked on a Mac: the Security section of Settings, the password window (the note and the
checkbox).

## 0.60

- **Square tabs, light theme:** the accent line under the active tab is back, as it was in 0.58.

Rounded tabs and the dark theme are unchanged.

## 0.59

Two touches to the tabs in the light theme; the dark theme is unchanged.

- **Rounded:** the active tab has a thin outline in the accent colour.
- **Square:** the active tab is only tinted; the accent line under it is gone.

Not checked on a Mac: how the outline looks.

## 0.58

The tabs' colours in the light theme go back to those of 0.54; the two styles stay.

- **Light theme:** the strip is the light grey it was, the active tab is tinted with the accent
  colour, and tab names are black.
  - **Square** is exactly the tab of 0.54: the tint and the accent line under the active tab.
  - **Rounded** keeps its capsule; the active one is filled with the same tint (a capsule has no
    line under it).
- **The dark theme is unchanged** (the grey active tab of 0.56).
- **"Square" is now the default style.** A style already chosen or saved stays as it is: change
  it in Settings → Appearance → Tabs → Style.

Not checked on a Mac: both styles in the light theme.

## 0.57

Tabs in the light theme, coloured the way Safari's tab bar is. In 0.56 the strip took the
system's window colour, which is pure white, and the white active tab was lost on it.

- **The strip with the tabs is grey** in the light theme; the active tab is white on it, in both
  styles. The tab under the pointer is a slightly darker grey. The thin outline of the active
  rounded tab is gone in the light theme.
- **The names of the other tabs are black again** in the light theme (they were dimmed in 0.55).
- **Rounded style:** a short line follows the last tab too, by the same rule as between tabs.

The dark theme is unchanged.

Not checked on a Mac: the shades in the light theme, the line after the last tab.

## 0.56

- **The strip with the tabs has the system's window colour** instead of a fixed grey. It follows
  the light and dark themes and the system's contrast setting, and the light active tab stands
  out on it better than before. The grey of Home and of an ended session is unchanged.
- **Rounded tabs are almost as tall as the strip** (2 pt less above and below), as in the design
  that was agreed; in 0.55 the capsule was lower than that. The company label keeps clear of the
  capsule's round end.

Not checked on a Mac: the strip's shade in both themes, the tall capsule, the place of the
company label.

## 0.55

- **Tabs in the system's colours, in two styles.** The blue fill and the blue line under the
  active tab are gone. Settings → Appearance → Tabs has a new first item, "Style":
  - **Rounded** (the default): every tab is a capsule; the active one is light with a thin
    outline, the one under the pointer grey, and short lines part plain neighbours.
  - **Square**: tabs over the strip's full height with hairlines between them, the active one
    light.

  In both, the active tab's name is a little bolder and the others' a little dimmer. Everything
  else is as before: a tab is as wide as its name, the company label sits at the top right, the
  close button takes the icon's place under the pointer, the VPN indicator stays at the right.
- **Settings → Appearance:** "Toolbar" is now the last section, after "Tabs".
- The sidebar's old safety net is removed: macOS no longer collapses the sidebar by itself (0.54),
  and the timer that would have opened it again never had to act.

Not checked on a Mac: how both styles look in the light and the dark theme, the company label
above a rounded tab.

## 0.54

- **Betas and releases.** Settings → Updates has a new switch, "Get beta versions", off by
  default. Without it the app offers only releases for everyone; with it, also the builds between
  them. Every 0.N is such a build, so **turn the switch on to keep getting them**.
- **No update that would not start.** Each build now says which macOS it needs (the libraries
  inside are built for the macOS of the machine that built them). The app does not offer a build
  that needs a newer macOS than this Mac has, and macOS itself says so if such a build is opened.
- **Releases for everyone** get a build of their own on GitHub's macOS 26 machine, started by hand
  ("Release for everyone" on the Actions page). It is not run by this version; nothing changes
  for the builds made on the owner's Mac.
- **VPN of a folder inside a folder.** With nothing chosen, such a folder takes the VPN of the
  folder above, but its properties said "No VPN". Now the list says "Same as the folder above
  (name)", and "No VPN" is a real choice: connections in that folder go without VPN whatever the
  folders above say. Existing folders keep working as before. Orkestro Classic does not know the
  new choice and reads such a folder as "same as the folder above".
- **The sidebar is not collapsed by macOS.** When the window got narrow with a remote desktop
  open, macOS hid the sidebar and the app opened it again a moment later. Now macOS is told not to
  hide it. The old reopening stays for this version as a safety net and writes a line to the log
  if it ever has to act.
- **RDP starts at the tab's size without polling.** The connection waits for the tab's view to
  report its real size instead of checking for it twenty times a second.
- **The app no longer carries the SSH and FTP code.** It lives in the helper only
  (`orkestro-ssh-ftp-helper`); the app itself does not load libssh2 any more. The build checks it.

Not checked on a Mac: the new switch and the update check with it, the folder's VPN list, the
sidebar when the window gets narrow with a remote desktop open, the first size of an RDP desktop.
The release-for-everyone build has not been run yet.

## 0.53

- **The SSH, SFTP and FTP helper is shut in a sandbox.** Before it talks to a server,
  `orkestro-ssh-ftp-helper` closes itself in, the way the RDP helper does. From then on it cannot:
  - read your files, the connections file or the key (downloads and uploads are read and
    written by the app, which hands it the bytes);
  - write anywhere on the Mac;
  - start other programs, reach the keychain or the clipboard;
  - open connections other than its own: SSH and SFTP reach the server's port only; FTP may
    reach any port, because an FTP server picks the ports of its data connections itself.
    Nothing can connect to the helper.

  If the sandbox cannot be turned on, there is no connection and the tab says so. Every build
  checks all of this on the Mac with the helper as it is in the app.
- The RDP helper is now called `orkestro-rdp-helper` (was `ork-rdp-helper`), so both helpers are
  easy to tell in Activity Monitor.

Not checked on a Mac: SSH, SFTP, FTP and FTPS sessions inside the sandbox in daily use (the
build checks the rules, not a whole session with a server).

## 0.52

SSH, SFTP and FTP now run outside the app, in a helper program of their own — the way RDP
already does. Nothing should look or work differently: this is the first step to shutting that
helper in a sandbox (next) and to updating the network parts without a new build of the app.

- **One helper process per SSH, SFTP or FTP tab** (`orkestro-ssh-ftp-helper`, inside the app).
  It is started when the tab connects and ends when the tab closes. The password goes to it
  over a private channel, not in its arguments or environment.
- **The app keeps what is yours.** The question about a server's key or certificate is asked by
  the app, as before. Files you download and upload are read and written by the app; the
  helper only moves their bytes over the network and never opens them.
- **Closing a tab does not wait for the server.** The app closes the helper's channel and goes
  on; the helper says goodbye to the server on its own (a second at most).
- If the helper stops unexpectedly, the tab says so ("The network module stopped
  unexpectedly") instead of the app going down with it.

Tested on Linux against real SSH and FTP servers through the helper. Not checked on a Mac: the
helper inside the app (it is started once during the build), terminal and file tabs in daily use.

## 0.51

When the internet was gone, the app could keep dialling a VPN for minutes: every click on a
server put one more 30-second attempt in a line, and nothing took an attempt out of it.

- **No network: the VPN is not dialled.** The tab says "No network connection" at once. (A
  network whose way to the internet is down still counts as a network: then the dial runs.)
- **A cancelled attempt stops.** Closing the tab or pressing Reconnect takes its attempt out of
  the line; one that is dialling stops at once. Before, it dialled for its 30 seconds anyway.
- **Tabs of one VPN share one dial.** Five tabs waiting for a VPN that does not come up get
  the error together, instead of five dials one after another.
- When macOS itself gives the dialling up, the error comes then, not after the 30 seconds.

The no-network check is not checked on a Mac.

## 0.50

- **A connection without a saved username or password first checks that the address answers.**
  Before, the window asking for them came first, and only after typing did the tab say that
  the server does not answer or the name is not found. Now that error comes at once and the
  window is not shown. With the username and password saved nothing changes: there is no
  extra check. For RDP, SSH, SFTP and FTP.

## 0.49

- **Settings → Order: "Lock dragging in the tree".** With it on, servers and folders cannot be
  moved with the mouse — a slip while clicking no longer drops a server into another folder.
  Off by default. To rearrange the tree, turn it off. Tabs and files in SFTP/FTP tabs are not
  affected. Not checked on a Mac.
- **Turning the master password off asks for it.** Before, a "Turn off?" question was enough,
  so anyone at the unlocked Mac could put the key back on the disk. A wrong password changes
  nothing.

## 0.48

- **Backups always open with what opens the connections file.**
  - Turning the master password on re-encrypts every backup with it. Before, the backups made
    earlier could no longer be restored.
  - Turning it off re-encrypts every backup with the new key on this Mac: they restore without
    a question. Before, a backup made with the master password brought the password back.
  - Each backup is re-encrypted into a temporary file, read back and checked; only when all of
    them are good do they replace the backups. A backup no key here opens (another Mac's, a
    damaged file) stays as it is.
- **Settings → Security: Change Password.** The current master password is asked for; the
  connections file and the backups are re-encrypted with the new one.
- **Connection and folder settings: ↺ next to a field with its own value.** A click puts the
  field back to "Default (…)". Fields that follow the default show it in grey. The fields are
  22 points narrower to make room for the arrow. Not checked on a Mac.

## 0.47

- **Backups stay restorable when the key changes.** Passwords in the connections file and in
  its backups are encrypted with the key in `vault.key`; a backup opens only with the key it
  was made with.
  - Deleting the connections file and starting the app used to make a new key over the old
    one: every earlier backup was then refused as "another key", for good. Now the new empty
    file uses the key that is there.
  - Whenever the key file does get another key (no usable key, the copy from Orkestro, the
    master password turned off), the earlier key is kept beside it as `vault.key.<date>`.
  - Restoring a backup made with an earlier key finds that key among the kept ones and makes
    it the key again, without questions. The same when the connections file was put back by
    hand.
  - The one exception is turning the master password on: then the keys are removed as before,
    so that nothing on the disk opens the older backups without the password.

  Backups whose key was overwritten before this version cannot be brought back.

## 0.46

- **"Server key / certificate changed" window: Return now means Cancel.** Before, Return
  connected, sent the password and remembered the new key. To connect, click a button. For a
  server seen for the first time nothing changes. (The window appears only when the server
  check is on.)
- **RDP: the password no longer travels in the helper's environment**, where other programs of
  the same user could read it while the tab was open. The app hands it to the helper over the
  private channel between them.
- **The RDP helper gets only the environment it needs** (home and temporary folders, language,
  connection settings), not everything the app was started with — the address of the SSH
  agent, for one.
- **The RDP helper's network is limited.** In its sandbox it can connect only to the port of
  its server (and to a Kerberos server and the system's name lookup); it cannot listen or
  talk to programs on this Mac. The sandbox tells ports apart, not addresses.

The build checks the sandbox on the Mac; a whole RDP session with these limits is not checked
on a Mac yet.

## 0.45

- **The RDP helper can no longer read your files.** In 0.44 it was shut off from the
  connections, the key and `~/Library`, but could still read Documents, Downloads, the Desktop
  and other disks — it needed that to paste files copied on the Mac. Now the app itself puts
  copies of the files you copy in Finder into the temporary clipboard folder, and that folder
  is the only place of yours the helper can read: the home folders, other disks, network
  folders and the temporary folders are closed to it.
  - Copy in Finder, paste on the server — as before. On the Mac's own disk the copy is made at
    once and takes no room; it is removed when the clipboard holds something else.
  - Files from another disk or a network folder are really copied first: a notice "Preparing
    the copied files for the server…" is shown, paste when it is gone.
  - A link inside a copied folder that points outside of it is not pasted.

  The build checks the sandbox on the Mac. Pasting files and folders on a server this way is
  not checked on a Mac yet.

## 0.44

- **The RDP helper is isolated.** The helper is the separate program that talks to an RDP
  server. Before it connects it now shuts itself into a macOS sandbox, so that a server that
  managed to break into it could not reach the rest:
  - it cannot read the connections file, its backups and the key (Orkestro X's and Orkestro's
    folders), `~/Library` (settings, keychains, browser and mail data) or the hidden folders of
    the home folder (`~/.ssh` and the like);
  - it can write only into the temporary folder for files copied on a server;
  - it cannot start programs, ask other apps to do things, or use the keychain and the Mac
    clipboard on its own.

  Files in the other folders stay readable, so copying files from the Mac to a server works as
  before (iCloud Drive and other cloud folders of Finder included). Files that lie inside the
  hidden folders can no longer be pasted on a server. If the sandbox cannot be set up, the
  connection is refused with an error. The build checks the sandbox on the Mac; RDP sessions
  inside it are not checked on a Mac yet.
- **Closing a tab never makes the window wait for the server.** With an SFTP tab open through
  a VPN, after the Mac slept and the VPN went down, the window could freeze for about a minute.
  Connections are now cut at once and tidied up in the background, with a wait of a second at
  most. The log notes when the Mac goes to sleep and wakes, and any close that takes longer
  than half a second.
- A connection that has gone away can no longer end the app with a "broken pipe" signal when
  no RDP tab had been opened before.

## 0.43

- **An open SSH tab no longer wakes the Mac 33 times a second.** The terminal now sleeps until
  the server sends something, a key is pressed or the window is resized, and wakes by itself
  once in 10 seconds to keep the connection alive. Nothing changes in how it types or scrolls;
  open terminals cost less battery.
- **RDP clipboard: only the server of the tab on screen is told what is on the Mac clipboard.**
  Before, every connected server learned of everything copied on the Mac or on another server.
  Copying from one server to another works as before: copy on the first, switch to the second
  tab, paste — text, pictures and files. Not checked on a Mac.
- **Files copied on an RDP server:** long names in other alphabets no longer fall out of the
  list (which also shifted the names of the files after them).
- **Every build now takes the newest FreeRDP, libssh2 and OpenSSL from Homebrew**; the versions
  are listed under each release.
- The checksum (SHA-256) of the .dmg is listed under each release. To compare a downloaded
  file: `shasum -a 256 <file>` in Terminal.
- The build removes the temporary folder it made the disk image from.

## 0.42

More from the code review.

- **Uploading a file over one with the same name asks first** (Replace / Skip). It used to
  replace silently. Every connections file saved before this version gets "Ask" once, whatever
  it held; Settings → Files → "A file with the same name" changes it back, and that choice stays.
- **Import:** before anything is imported, the window lists the connections already in the tree
  that the file will change (same name and address in the same folder) — their username, port,
  password and settings come from the file.
- **Export to .rdm** says how many FTP/SFTP connections were left out (RDM has its own format
  for them).
- **With a master password, an export asks for it again** (.rdm and .orkestro-share): the app
  may have been left open.
- **Master password:** "At least 4 characters" instead of "Password is too short". With backups
  on, a new backup is made right after the master password is turned on or off — the earlier
  ones need the old key and can't be restored.
- **A password that could not be encrypted is not lost silently:** the connection's window stays
  open and says why. The same for a remembered server key or certificate that could not be saved.
- **Downloading a folder** no longer goes into links to folders inside it: a link leading back up
  made the download go round until the path was too long. A link you pick yourself is still
  downloaded as a folder.
- **RDP clipboard:** copying more than 4096 files and folders at once says that only the first
  4096 will be pasted on the server (before, the rest was dropped silently).
- **FTPS with the certificate check on:** the certificate is read from the TLS handshake alone.
  The connection no longer starts with a login attempt as "anonymous" (a failed login in the
  server's log each time).
- **SSH and SFTP with the key check on:** if the server's key can't be read, there is no
  connection (it used to go on unchecked).
- **RDP:** the graphics mode and sound setting reach the helper only as one of their known
  values; the helper refuses a list of options too long to read whole.
- **SSH:** the socket and the terminal loop's stop flag are shared between threads safely
  (closing a tab at the wrong moment could act on a socket that was already closed).

## 0.41

Security and reliability fixes after a review of the code. Nothing in everyday use looks different
except the lines marked "visible".

- **Import from Remote Desktop Manager.** The copy of each imported RDM record that Orkestro X
  keeps (so that an export back to .rdm loses nothing) no longer contains RDM's own form of the
  passwords or the password history: RDM protects them with a key that is the same for everyone,
  so they could be read from the connections file without its key. Records imported earlier are
  cleaned when the file is opened, and so are the backups. Passwords themselves, and export to
  .rdm, work as before.
- **FTPS, with the certificate check on.** The accepted certificate's key is now required in the
  TLS handshake of every connection — login, transfers, reconnects — before the username and
  password are sent. Before, the check came after the login. If the certificate can't be read,
  there is no connection.
- **Files from another Orkestro X (.orkestro-share).** Only known settings are taken from the
  file. The address, port and username come only from their own fields, so a file can no longer
  move an existing connection to another address while keeping its saved password. A file can
  turn a server check on for a connection, never off.
- **No more crashes on damaged data:** made-up numbers in a shared file, in the connections file,
  in file sizes from a server and in a picture from an RDP server's clipboard.
- **Backups (visible).** A backup made with another key — for example before the master password
  was turned on — is marked "another encryption key" in Settings → Security and can't be
  restored; before, restoring it replaced the connections file and then failed. A damaged backup
  is marked too.
- **RDP with NLA on** accepts NLA only. Before, a server (or someone in between) could answer
  "TLS without NLA" and get the password. A very old server without NLA now needs NLA turned
  off in the connection's properties.
- **Connection counts (visible).** With Home off and nothing open, the page says how many
  connections there are by type ("48 connections · RDP 30 · SSH 10 · SFTP 5 · FTP 3") instead of
  "No open connections". Home shows the same line: SFTP apart from FTP, no folder count.
- **Two questions at once (visible).** When two connections ask for a password or about a server
  key at the same moment, the questions are shown one after the other. Before, the second replaced
  the first and the first tab stayed "connecting" for good. Closing a tab takes its question away.
- **RDP errors in plain words (visible):** "Wrong username or password", "The password has
  expired", "The account is locked" and so on; FreeRDP's own text is shown small under it.
- **Certificate window (visible)** says why the certificate needs a look: issued by the server
  itself (usual for RDP) or by an unknown authority, and whether its name matches the address.
- **A failed save of the connections file (visible)** stays on screen until it is closed or a
  later save works, and is written to the log. Before, the notice disappeared after 6 seconds.
- **A copied password** stays on this Mac (it is not handed to your other devices through
  Universal Clipboard) and is removed from the clipboard when Orkestro X quits, not only after
  60 seconds.
- **Names from a server with line breaks or other control characters** are refused in "Open in
  Terminal" and in FTP commands: such a name could run a command of its own.
- **Export to .rdm (visible)** asks whether to include passwords, and says that an .rdm file keeps
  them in a form anyone with the file can read. A folder exported from the tree goes through the
  same window.
- Build: a release is published only when the tests pass; the build stops if a library the app
  needs is missing; only the publishing step may write to the repository.
- Tests, comments and notes use made-up names only.

## 0.40

- The company label on a tab is shown only where it tells tabs apart: when another open tab has
  the same name and comes from another folder. Settings → Appearance → Tabs → "Company on the
  tab": Always, Only for tabs with the same name (default), Never.
- Tab icons are the label colour again, as before 0.37; the active tab's icon has the tree's
  icon colour.

## 0.39

- Tabs: the name is in the middle again; the company is a small label in the tab's top right
  corner (the two-line look is gone). The settings in Appearance → Tabs apply as before.
- A connected RDP tab's icon is an outline, as in the tree (macOS tinted the monitor's screen).
- Settings → RDP → Rendering: "Standard" is named Core Graphics; the hint says which processor
  draws.

## 0.38

- A connected tab's icon has the tree's icon colour (blue by default), not the green live icon.
- Settings → Appearance → Toolbar lists only the buttons that are on; the others are added from
  "Add button" in the last row.
- Settings: the "Text rendering" option is gone (always as in macOS); hints removed under Order,
  icon size and RDP performance; the Rendering hint no longer calls the switch temporary; the
  tab company example is "Company (admin)".

## 0.37

- RDP: the first key combination after coming back to the window works at once. The Caps Lock
  state is sent before a modifier key, as in Orkestro; sent with the next key, it made the server
  release the modifier, so the first ⌘V typed a plain "v".
- Tabs show the state on their icon: a blue arc going round while connecting, the green icon of
  the tree while connected, grey and dimmed once the session has ended.
- Tabs have a second line with the company (the connection's folder). Settings → Appearance →
  Tabs: on or off, how long the company may be (short, medium, long, in full), with or without
  the bracketed tail ("Acme (AB-3, 11)" → "Acme").
- File → Reopen Closed Tab (⇧⌘T) opens the connection of the tab closed last.
- The sidebar keeps its width between launches: only a width set by dragging the divider (or the
  double click) is saved, and it is set outright at launch.
- After a double click on the sidebar's edge the cursor is the arrow again at once.

## 0.36

- Settings → Appearance → Toolbar: each button is a toggle with its label, as in the RDP and VPN
  sections, so its row and switch are the same size as there (a bare switch beside the label came
  out full size and the rows taller). The order arrows are small and without frames.

## 0.35

- The menu bar is built by the app itself, item by item, as in Orkestro (the app now runs on
  AppKit's life cycle; the main and Settings windows are AppKit windows with SwiftUI inside).
  No stray separator at the top of View, nothing hidden or moved after the fact. macOS's window
  tab items, Dictation and Emoji & Symbols are turned off.
- Tab names are always the system's label colour (#242424; light in the dark theme), whatever
  the tree's text contrast.
- The toolbar icons sit at the sidebar's right edge and move with it (as in Royal TSX).
- VPN checks stop while the app is hidden (⌘H) and resume when it is shown, as in Orkestro.
- Settings → Appearance → Toolbar: one row per button, as in Orkestro (icon and name, order
  arrows and a switch); buttons that are off come last, dimmed.
- Download and upload progress stays visible to the end, in the window and in the notification
  card: the progress events said "queued" with no size, so the bar gave way to "queued".

## 0.34

- FTPS: a transfer right after an upload no longer fails on servers that want the TLS session
  reused (vsftpd's default). When the server refuses the data connection before any data ("522 …
  session reuse required"), the transfer is tried once more on a new connection. This was also
  the test that failed now and then (`testFtpsImplicit`); a new test repeats upload → upload →
  download 30 times over implicit and explicit TLS.
- Build: artifact actions updated (no more Node.js 20 warning); the RDP helper's expected FreeRDP
  is 3.34.1, the version it is built with (a bug-fix and security release; no API change that
  touches the helper).

## 0.33

- Text contrast, two steps: high is pure black (white in the dark theme), normal is the dark grey
  that "high" was before 0.32 (the system's label colour). The light grey is gone. Tree and tab
  names both follow the setting.

## 0.32

- Names in the tree are pure black at high text contrast (white in the dark theme), as in
  Orkestro; they were the system's 85 % black. Tab names follow the same setting: black at high
  contrast, grey at normal.
- A double click on the sidebar's edge brings its width back to 280 pt.
- Clean-up, no change in behaviour: the code left from the window toolbar items of 0.24–0.31 is
  removed (strip margins and re-layout ticks, toolbar row and column probes, the split view item
  lookup that never found the sidebar).

## 0.31

- The icons and the tabs follow the sidebar's edge again (in 0.30 the strip could not find the
  sidebar): the edge is taken from the split view's own resize notification, and from the
  sidebar's own measurement if that gives nothing.

## 0.30

- The toolbar icons and the tabs are one strip of our own across the window's title bar row (a
  title bar accessory), not window toolbar items. macOS no longer lays them out, so a quick drag
  of the sidebar's edge can't hide them in » or shift them; the sidebar's edge is read in the same
  pass in which it moves.
- The first tab starts right at the sidebar's edge.

## 0.29

- No more jump of the tabs when the sidebar's edge starts moving: the tab strip no longer
  narrows by 60 pt during the move (for one frame macOS kept it centred on its old place and the
  tabs jumped 30 pt right). If a very quick drag hides the tabs in », they come back once it
  stops. The VPN indicator no longer moves left while the edge is dragged.

## 0.28

- The sidebar's toolbar icons no longer jitter: the row's width is in whole points and changes
  only by a whole point (fractions kept the width and the row's position chasing each other).
- The first tab's background always reaches exactly the sidebar's edge: the column's edge is
  measured at the same moment as the tabs, also as soon as the sidebar's divider moves, and the
  fill keeps its length while the edge is moving (it overshot onto the sidebar or fell short).

## 0.27

- Tabs: the backgrounds (active tint and underline, hover tint, hairlines) are drawn in the tabs'
  own toolbar item, past its edges, over the toolbar row's whole height. They are always shown
  (as in 0.25) and no longer trail the names while the sidebar's edge moves. The layer under the
  toolbar is gone; the toolbar row keeps its height.
- The sidebar's » is narrower than the narrowest icon: icons go into it one at a time.

## 0.26

- While the sidebar's edge or the window is moving, the tabs' backgrounds are hidden and only
  their names move; the backgrounds come back once it has stopped (they trailed the names).
- The sidebar's toolbar icons are one element whose width is measured on this Mac: as many icons
  as really fit are shown, the rest are in our own ». macOS's own » no longer appears when the
  sidebar gets narrower, and the tabs no longer go into it.
- With the sidebar hidden, the room next to the window buttons is the icons' measured width.

## 0.25

- Hiding Home (View → Show or hide Home) hides the screen too, as in Orkestro: with no connection
  open the window shows "No open connections"; if Home was the active tab, the last session is
  shown instead.
- Tools and Help are in the app's language from launch (they were in English until the first
  click in the tree), and the menu bar follows a language change at once.
- Help is macOS's own menu, last by itself: Window and Help no longer swap places. It now has
  macOS's search field.

## 0.24

- The tabs are no longer left in » after the sidebar's edge is dragged quickly: the strip keeps
  a margin while the width is changing and is laid out again when it has stopped.
- The sidebar's toolbar has its own » at the end of the row: the buttons that don't fit in the
  sidebar's width are in its menu, with icons and names. Toolbar buttons also have names in
  macOS's own » menu.
- Window and Help no longer swap places for a moment when the menu bar is rebuilt.
- Settings → RDP: Rendering is a pop-up list in the Graphics section.

## 0.23

- RDP with Metal: sharp again. The picture is drawn in the screen's own pixels, each remote
  pixel as a clean block (0.22 left the last scaling step to the system, which smooths), and it
  sits on the screen's pixel grid.
- Settings → RDP → Rendering: Metal (default) or Standard, the previous way. A temporary switch
  for comparing the two; it applies to open sessions too.

## 0.22

- RDP: the remote desktop is drawn with Metal. Only the changed part of the picture goes to the
  graphics card, which scales and shows it, at most once per display refresh. Less processor
  work at large resolutions and with fast-changing pictures.
- If Metal can't be set up, the previous way of drawing is used. It can also be forced:
  `defaults write com.cfteamoo.orkestro.native rdpRenderer cg` (and `defaults delete …
  rdpRenderer` to go back).

## 0.21

- Tabs: the hairlines between tabs run over the whole height; none on either side of the active
  tab; the first tab's background reaches the sidebar's edge (no gap before it).
- Settings → Appearance → Toolbar: the "Toolbar style" and "Labels under icons" switches are
  gone. The toolbar is always compact and without labels.
- Settings: RDP comes before SSH.
- The dark (or light) theme chosen in Settings applies to the whole app: the Settings window,
  property sheets and menus, not only the main window.
- Properties: the VPN field no longer flashes "not found" when the sheet opens. The VPN list is
  loaded at launch and kept.

## 0.20

- Tabs are as tall as the toolbar row: the active tab's tint, its underline (now right on the
  line under the toolbar) and the hairlines between tabs are drawn under the toolbar, over its
  whole height. The toolbar row itself keeps its height.
- When macOS collapses the sidebar by itself (the window gets smaller with a remote desktop
  open), it opens again at once. Only View → Show or hide sidebar hides it; dragging its edge
  all the way left no longer does.

## 0.19

- Flat tabs (the owner's choice): no outlines, the strip's full height, hairlines between
  them; the active tab keeps its blue tint and underline. Width by name, as before.
- The sidebar no longer collapses by itself when the window gets smaller with a remote desktop
  open; only the menu command hides it.
- The tab strip is not hidden in » when the sidebar is hidden: its width allows for the window
  buttons and the toolbar icons in the same row.
- After the window changes size the toolbar is laid out again (tabs came back only after a
  click in the tree).
- The remote desktop picture sits in a container that accepts any size.

## 0.18

- Tabs keep their own width (by name) and go one after another up to the VPN indicator: they no
  longer squeeze into the left half of the strip. A stack offered the tabs and the free space
  equal shares, and tabs that could shorten their names settled for half.
- The tab strip's width is set outright (the strip minus the VPN indicator).

## 0.17

- The tabs take the whole strip up to the VPN indicator; the empty space after the last tab
  moves the window (two flexible views split the strip and the tabs ended in the middle).
- No capsule under the toolbar icons.
- Long server and folder names in the tree are cut at the end, not in the middle.
- VPNs with long names appear in every VPN list: `scutil` cuts such names and drops the closing
  quote, and those lines were skipped. The full name comes from `networksetup`.

## 0.16

- Right-clicking (or Control-clicking) a tab shows its menu: the click is caught for the whole
  app before the window toolbar, which took it for its own menu, can.
- The tabs take the strip first and the free space comes after them (they split it in half and
  the tabs ended in the middle).
- The VPN indicator sits closer to the right edge.
- The toolbar icons stand evenly: the same gaps between them and at both ends of the capsule.

## 0.15

- Right-clicking a tab shows its menu again (in the window toolbar, the toolbar took the right
  click for its own menu).
- The tab strip runs to the right edge and follows the window's width; the VPN indicator sits at
  its right end, inside the strip, so it no longer jumps or hides in ».
- SSH: once a session has worked, reconnecting keeps the terminal and its text in view under a
  slim "Reconnecting…" bar, as in Orkestro; the full connecting screen is only for the first
  connection.
- The connecting screen has the light grey of Home.
- Larger toolbar icons in the compact toolbar (the row stays 38 pt).

## 0.14

- The tabs and the VPN indicator are in the window toolbar itself (as Safari's tabs): the toolbar
  centres them and handles their clicks, so they work in every state, compact or regular. Before,
  they lay under the toolbar, which took their clicks after an SSH session ended (compact).
- After Reconnect, a dropped SSH connection reporting its end late no longer brings the
  "Reconnect" bar back over the new session.

## 0.13

- The tabs are centred in their row, in line with the window buttons (compact and regular).
- After an SSH session ends, the tabs can be clicked again: the terminal kept its old height
  under the "ended" bar and took the clicks meant for the tabs. The terminal and the RDP picture
  now take exactly the room they get.
- Cards and messages at the lower right are almost opaque, as in Orkestro, and read well over a
  black terminal or a Windows desktop.
- File counts in Russian have the right endings ("2 файла", "5 файлов").
- A softer tab outline.

## 0.12

- The tabs stay at the top of the window when a session ends after its VPN drops: the ended tab
  made the right column taller than the window, which then sat centred and slid the tab row out
  at the top. Each tab now gets exactly the room under the tab row.
- The tabs no longer slide under the sidebar (0.11 removed the tab strip's side inset too).

## 0.11

- The tabs no longer drift down, up or out of sight (SSH tabs showed none): the tab strip sits
  under the window toolbar and macOS inset it by the toolbar's height. Now it scrolls sideways
  only.
- Tabs have a 1 pt mid-grey outline.
- Settings → Toolbar: compact (the default, a lower row) or regular toolbar (larger icons, a
  higher row); the tab row follows it.
- VPN names are shown without the spaces macOS may keep at their edges.

## 0.10

- The tab row is the grey of Home; the active tab keeps its blue tint and line. The frosted glass
  under the tabs is gone, and with it the tabs cut in half in 0.9.
- The VPN menu drops down under the indicator instead of covering it.
- When a VPN goes down (or is disconnected), the open sessions that go through it end at once and
  say "VPN … is off — the connection was lost" (RDP would otherwise wait minutes for TCP).
- A server that announces the same files again (e.g. when its tab is shown again) no longer makes
  them download a second time while they are still on the Mac clipboard.
- New Settings section "Notifications": cards for RDP file copies (any size by default) and for
  file tabs (from 1 MB), the "download finished" notice, the Dock bar, and up to what size RDP
  downloads at once (10 MB by default).
- Settings: "Connection list" is called "Appearance" again, with a palette icon.
- Menu bar: the empty Format menu is gone and Help is last, after Window.
- Colour swatches are all round, as in Orkestro: a rainbow for the system colour, a dashed + for
  your own colour until it is chosen (the macOS Colors window).

## 0.9

- The tabs are back: in 0.8 the frosted glass of the tab row covered them. The row is now hosted
  inside the glass.
- The VPN indicator opens a real menu: nothing is preselected and the item lights up under the
  pointer.
- A dropped session says why in plain words: "Connection to the server was lost", or, when the
  connection's VPN is no longer up, that the VPN is off. The library's own text is shown small
  under it.
- SSH: the "ended" bar pushes the terminal down instead of covering its first lines.

## 0.8

- Toolbar icons are filled Apple symbols in the toolbar's dark colour (the pencil, which Apple has
  only as an outline, is drawn filled); the row stays compact.
- The tab row is the same frosted glass as the sidebar.
- RDP picture scale slider: 50 % at the left, 100 % in the middle, 200 % at the right, with labels
  under it, as in Orkestro.

## 0.7

- Toolbar icons are Orkestro's own (Lucide, 1.6 px lines, 20 pt) in the toolbar's grey; the row
  stays compact.
- The app icon is built in the macOS 26 format, so the Dock gives it depth and glass like the
  other apps (and follows the dark and tinted Dock looks).
- The VPN indicator next to the tabs shows its green dot again.
- Home and the "Session ended" view of RDP and file tabs have a light grey background.
- Hints in the properties run under the whole row, as in Settings.

## 0.6

- Compact window toolbar: the top row is 38 pt again, tabs in line with the window buttons.
- Toolbar icons are thin outlines in one style (Collapse All is a folder with a minus).
- An open connection's icon is drawn as in Orkestro: green outline, light green inside the screen.
  An ended or failed session no longer shows its connection as open in the tree.
- Properties: every pop-up is as wide as the fields; hints are shown whole, as in Settings.
- RDP and file tabs show "Session ended" in the middle of the tab, with Reconnect and Close (SSH
  keeps its bar at the top).

## 0.5

- The sidebar buttons are in the window's own toolbar, drawn by macOS (sharp, the window buttons
  centred beside them); buttons that don't fit go into ». Their size is the system's, so the
  toolbar size setting is gone; labels under the icons still work. The tab row has the toolbar's
  height, in line with the window buttons.
- Connection and folder properties: white window with light grey cards.
- Tree icons are outlines in one colour (the monitor of RDP connections is no longer tinted).
- The black terminal (and the RDP and file tabs) no longer shows through the sidebar.

## 0.4

- Files copied on one Windows server can be pasted on another: once they reach the Mac
  clipboard they are offered to the other RDP sessions too (as in Orkestro).
- RDP file copies move the progress bar on the Dock icon, like file tab transfers. When a
  download finishes while Orkestro X is in the background, a system notification says so.
- Notifications sit 60 pt above the bottom, clear of a remote Windows taskbar.
- The "Session ended · Reconnect · Close" bar is at the top of the tab.
- Sidebar toolbar: the buttons sit on a glass capsule with dark icons, easier to see.
- Tabs are rounded chips again, as in Orkestro.
- Connection and folder properties laid out as in Orkestro: grey window with white cards, lines
  between rows, the label and its hint on the left, fields in a column on the right; copy and
  show buttons inside the fields. Showing the password puts the saved one into the field.

## 0.3

Brings the window closer to Orkestro.

- Sidebar as in Finder on macOS 26 (the system sidebar), resizable; its width is remembered.
- Menus: no extra system items; Edit has Cut, Copy, Paste and Select All only; Help has About,
  GitHub and Show Log; Check for Updates sits under Settings.
- Tree: a selected row shows a white icon and arrow (grey selection when the tree is not
  focused); open connections are bold with a green outline icon, and a click on one switches to
  its tab. Keys: Enter renames (the whole name selected), ⌘⌫ deletes, ⌘D duplicates, ⌘O opens
  the properties. Right-click menus in Orkestro's order ("Open another session" for SSH only, and
  only while one is open); the empty space offers New Folder / RDP / SSH / FTP. Dragging shows a
  line before or after a row, or a frame around a folder it goes into.
- Properties: tabs General, Login, Display, Keyboard, VPN; labels on the left, framed fields on
  the right; Enter saves. Certificate / host key check, NLA and console session are on the Login
  tab under Security, with "Remembered <date> · Forget" for an accepted server. Copy buttons for
  the address, username and password; show / hide the password. The folder editor uses the same
  layout.
- Tabs styled as in Orkestro: the active tab is tinted and underlined, a closed session is
  dimmed, the close button takes the icon's place on hover. Tab menu in Orkestro's order. SFTP
  tabs are titled "Name · SFTP".
- Home: totals by type (RDP, SSH, FTP) and folders, no logo; results show the address and the
  folder path; Esc clears the search; a folder result is shown in the tree. VPN appears in the
  status line only when something uses a VPN; a failed backup opens Settings on click.
- Darker app icon.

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

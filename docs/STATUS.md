# Status

Kept up to date for the owner and for future sessions. Spec: `docs/FEATURES.md`; what each build
changed: `RELEASE_NOTES.md`.

## Released

Pre-releases **0.1 – 0.96**, releases **1.0** (14 Dec), **1.1** (20 Dec) and **1.2** (27 Dec), betas **1.1-beta1 – 1.1-beta10**, **1.2-beta1 – 1.2-beta13**, **1.3-beta1** (2–5 Dec 2026). 1.0 comes when everything in `docs/FEATURES.md` works
and the owner has checked it.

## What is there

- **Core (`OrkestroCore`, no AppKit, tested on Linux):** JSON model that keeps unknown fields;
  Orkestro's schema-2 vault (AES-256-GCM, Argon2id master password), migrations, atomic writes,
  backups and safe restore, copy from Orkestro on first launch; tree operations; UI strings en/ru;
  VPN parsers and engine; SSH on libssh2; files: SFTP on libssh2, FTP/FTPS on the system libcurl
  with the accepted certificate's key pinned, `FilesEngine`; import/export: .rdm (RDM's built-in
  key) and `.orkestro-share`; RDP: helper protocol, display settings, key codes; plain words for
  raw connection errors; a small X.509 reader for the trust check.
- **App (`OrkestroApp`, macOS only):** AppKit life cycle with its own menu bar; one window with a
  compact system toolbar, icons and tabs in a title bar accessory (`WindowStrip`); sidebar tree,
  Home, editors, Settings; SSH terminal tab (SwiftTerm); file tab; RDP tab (helper session, Metal
  or Core Graphics picture, clipboard text/images/files, certificate check); VPN controller;
  notifications; update check; log.
- **RDP helper (`native/rdp-helper`):** Orkestro's helper (C on FreeRDP 3), a separate process.
- **CI:** Tests on Linux against a real sshd and two vsftpd — for every push to a working branch,
  and as a job of Release for a push to main. Release builds on the owner's Mac (self-hosted
  runner) and publishes from a Linux job only when VERSION is new, RELEASE_NOTES.md has its
  section and the tests pass.

## Checked by the owner on a Mac

- 0.1 / 0.2: launch and copy from Orkestro, SSH, SFTP, FTP, VPN, .rdm import, tab dragging, the
  terminal cursor, RDP with DOMAIN\user, the Settings button.
- 0.3 – 0.9: menus, tree, Home, the dark icon, the system sidebar, the Properties layout, tabs,
  notifications, server-to-server file copy, Dock progress, the compact toolbar, the open
  connection's icon, "Session ended" (RDP / files), the app icon, the VPN dot.
- 0.39, 0.40 and 0.41: every item of the builds (5 Dec 2026). Not covered by that check of
  0.41: FTPS with the certificate check on (key pinning with the system libcurl of macOS) and
  the notice that stays after a failed save.
- **0.42 is not checked yet.** "Not checked on a Mac": the list of connections an import will
  change, the master password question before an export, the notice about more than 4096
  copied files, the FTPS certificate read without a login (system libcurl of macOS).
- **0.43 is not checked yet.** "Not checked on a Mac": the Mac clipboard going only to the RDP
  server of the tab on screen (`RdpClipboard.offerToActive`, told by `MainView` on a tab
  change) — a paste right after switching tabs must find it; the helper's file list with long
  names. The SSH loop sleeping in poll() with a wake pipe is covered by a test against sshd.
- **0.44 is not checked yet.** The RDP helper's sandbox (`native/rdp-helper/box.c`, applied in
  `main` before the connection; folders from `VaultPaths.privateFolders` and
  `RdpClipboard.tempRoot`): the build runs `--boxtest` on the Mac, but a whole RDP session in
  the sandbox (sound, NLA, clipboard files both ways) is "not checked on a Mac". The freeze
  after sleep was not reproduced on Linux (the tests with a relay that stops answering pass
  with the old code too); closing is now off the window's thread, and the log has sleep, wake
  and slow closes to tell what happens if it comes back.
- **0.45 is not checked yet.** The helper reads the user's files only from the clipboard folder:
  `ClipboardStage` (core, tested) copies what was copied in Finder into
  `tempRoot/out-<id>/<n>/<name>`; `RdpClipboard.offerFiles` does it off the main thread and
  sends the helper those paths; `box.c` closes the home folders, `/Volumes` and the temporary
  folders. "Not checked on a Mac": pasting files and folders on a server, the notice for slow
  copies, the removal of the copies.
- **0.46 is not checked yet.** "Not checked on a Mac": Return = Cancel in the changed-key window
  (`TrustSheet`), an RDP session with the password sent as the first message (type 15) and the
  network limited to the server's port (`box.c`).
- **0.48 is not checked yet.** "Not checked on a Mac": the ↺ arrow in the editors (`ResetArrow`,
  `WithReset` in `Editors.swift` — it is drawn left of the controls column with a negative
  padding: its place, its size and whether a click reaches it), the Change Password fields in
  Settings → Security. The re-encryption of backups (`VaultStore.prepareBackups`) is covered
  by tests.
- **0.52 is not checked yet.** SSH, SFTP and FTP run in `orkestro-ssh-ftp-helper` (target
  `OrkestroNetHelper`, all its code in `OrkestroCore/Net`): `NetHelperServer` is the helper's
  side, `RemoteShell` and `RemoteBackend` the app's, `NetProtocol` the messages. Local files
  stay in the app (`LocalFile` handed over; downloads arrive as pieces with offsets, uploads
  are asked for piece by piece). Tested on Linux through the real helper against sshd and
  vsftpd. "Not checked on a Mac": the helper in `Contents/Helpers` finding the bundled
  libraries (the build starts it once), terminal and file tabs in use, closing tabs, sleep.
  No sandbox yet: that is the next step.
- **0.53 is not checked yet.** The network helper's sandbox: `NetSandbox` (rules as text, built
  from `NetStart.hidden`, the helper's own folder, home and temporary folders; applied in
  `NetHelperServer` on the start message, before connecting; `Sources/CSandbox` holds the
  system call). The build runs `orkestro-ssh-ftp-helper --boxtest ssh` and `--boxtest ftp` on the
  Mac (`scripts/build-app.sh`). "Not checked on a Mac": whole SSH, SFTP, FTP and FTPS sessions
  in the sandbox. If one of them stops connecting after 0.53, look at the rules in
  `NetSandbox.profile` first. The RDP helper's file is `orkestro-rdp-helper` now.
- **0.54 is not checked yet.** Update check: `UpdateCheck` (betas only with the `betaUpdates`
  setting; a release's text says "Requires macOS N", written by the build from the highest
  `minos` in the app). `public-release.yml` (releases for everyone, by hand, on `macos-26`) has
  never run; `build-mac.yml` is the build both release workflows call. A folder's
  `vpnMode: "none"` (`Node.folderWithoutVpn`, `Tree.vpnAbove`). The network code is the
  `OrkestroNet` module. "Not checked on a Mac": the switch, the folder's VPN list,
  `SidebarKeeper` (the split view's `minimumThicknessForInlineSidebars` set to 0; the old
  reopening in `MainView` logs "sidebar: macOS collapsed it by itself" if it still has to act —
  remove it once the log stays clean), `RdpCanvasView.waitForRealSize`.
- **1.3-beta1 (not checked on a Mac):** `TabColors.sets` has "blue" (#DCE7FA) with `hover` #CDDCF6 and `line` #B9C9E6 (side lines, separators, outline, the line under the row; nil in the greys: the old colours); Background → Color uses `pageSets`, without it. The tree's empty-space menu has no drag lock.
- **1.2-beta13:** `SftpBackend.shareFrom` 1 MB; `SplitPlan` steps get shorter towards the end (`leftNow / 16`, at least 64 KB).
- **1.2-beta12 (the owner, 27.12: works, up to 11 MB/s from an RDP server):** `cf_hold_local_copy` holds every copy on the Mac back while a download runs (the owner, 27.12: a Windows server gave a locked set up after one); `g_lock_failed` is gone.
- **1.2-beta11 (not checked on a Mac or a Windows server):** `clipfiles.c`: 64 KB pieces asked ahead (`ahead_locked`: what came in about a second, 256 KB – 4 MB), the set being downloaded (`g_dl`) apart from the one announced last (`g_rem`), locked with CB_LOCK_CLIPDATA (`cf_new_server_copy`); without a lock, or once a locked set was refused after a copy on the Mac (`g_lock_failed`), the Mac's copy is held back until the end (`cf_hold_local_copy`). The server's own locks: a request for a set no longer on the Mac clipboard is refused (`old_set_locked`). `RdpClipboard.laterLists`. Log lines "copy: …". `SplitPlan` (tested): one SFTP file shared out among up to `SftpBackend.perFile` connections, from `shareFrom`, after `shareAfter`; `LocalFile.put/take(at:)`. `DragLockNotice`: 10 minutes, 1 hour, a cross. `build-mac.yml` reads the versions in use.
- **1.2-beta10 (not checked on a Mac):** setting `iconOpensProperties` (`TreeRow.iconIsButton`). The tree's lock: `AppModel.treeLocked` (the setting, unless `dragAllowedUntil`), `DragAttempts` (core, tested) and `DragLockNotice`, a popover on the row; the attempt is a `DragGesture` in `TreeDragSource`. Home's switch only in the View menu. `VaultStore.prune` counts every backup together again (the owner, 27.12).
- **1.2-beta9 (not checked on a Mac):** `AppModel.sheetClosed` chooses the tab on screen again (`select(tab:)`): keyboard and selection in the tree both go back to it.
- **1.2-beta8 (not checked on a Mac):** the picture stop of 1.2-beta5 is gone (`RdpProtocol.picture`, helper `show_picture`): on the owner's servers it flickered on the way back to a tab. `RdpCanvasView.paused` stays: 10 s off screen → not drawn, drawn at once when it is back. Helper `set_line_watch` / `watch_line`: keep-alive after 15 s, 3 probes 5 s apart, unconfirmed data 30 s — through FreeRDP's settings, and on macOS `TCP_KEEPALIVE` and `TCP_RXT_CONNDROPTIME` set after `TCPConnect` (`freerdp_set_io_callbacks`); the options are checked by `test_clip.c` in the build on the Mac.
- **1.2-beta7 (the owner, 23.12: works):** `TreeRow`: the double click is a `SpatialTapGesture(count: 2)` that decides by its own place (icon: Edit, else connect) — on the owner's Mac the second click of a double click did not reach the simultaneous single one. `AppModel.edit(_:keyboardBack:)` and `sheetClosed()` (the sheet's `onDismiss` and `NSWindow.didEndSheetNotification`): the keyboard goes to the tab on screen after the properties opened from an icon. The version in the log at the start.
- **1.2-beta6 (the owner, 23.12: bringing the RDP tabs back over a VPN works; clipboard pictures not checked):** `RdpReturn` (core, tested): the plan of bringing a dropped RDP session back — wait (`Need`: network, VPN; 10 minutes of a clock that stands still in sleep), at most 5 attempts 5 s apart, five again after a wait, a session that holds less than 60 s goes on with the attempts it had; `isDrop` / `isRefusal` by the helper's error text. `Sessions.comeBack` / `bringBack` / `attempt` do it (`SessionStatus.returning`, grey tab, `ReturningCenter`); `VpnEngine.join` / `leave` — a tab goes through a VPN that is up, never dials one and holds none while it waits; `vpnCameUp` starts the attempts of a tab again that gave up less than 10 minutes ago. Tree: `TreeRow.clicked` — first click on an icon selects only, the second opens Edit. Clipboard pictures: `RdpClipboard.imageWork` (one queue; converted when a server asks). Helper message 18 CURGONE.
- **1.2-beta5 (not checked on a Mac):** `RdpSession.checkVisibility` (active tab, window neither minimized nor hidden; called from MainView's `activeTabId`, AppMain's four notifications, the canvas coming into a window, the first picture): off screen for `pauseAfter` 10 s → `RdpProtocol.picture(false)` (message 16, helper `show_picture` = `gdi_send_suppress_output`; on again it also draws what lies in the graphics pipeline's surfaces) and `RdpCanvasView.paused`. As with a minimized mstsc, Windows does not draw a session whose picture is off: programs on the server that work by looking at the screen see nothing. `NetworkWatch` (SCDynamicStore) → `VpnController.networkChanged`: a look 1 s after the last change and 2 s later, a 60 s timer besides. `TreeRow.clicked`: the selected row's icon = Edit, by the click's place, no gesture of its own.
- **1.2-beta4 (not checked on a Mac):** `outsideTask` / `NSAlert.confirmed()` (`OutsideTask.swift`): `runModal` asked from a task goes through the run loop — inside a main queue block it held the main queue (VPN switch, updates, import result). `SshShell.run`: keys first, then at most 128 KB of output a round; `maxUnshown` / `shown()` (message `NetMessage.shown`, `RemoteShell.maxUnshown` 256 KB, reported by `SshSession` after `feed`); SSH window 256 KB; typed bytes without room at the server wait while the output is read. `SshSession.applyColors` on the view's `colorScheme`, `SessionState.terminalBackground`. The swap script's `$1`: "open" after Restart, else the app stays closed.
- **1.2-beta3 (not checked on a Mac):** `EditedFiles` (core, tested) belongs to the file tab, not to its `FilesEngine`: it watches the local copies, sends saves through the attached engine (`attach(nil)` when the connection ends), tells `.waiting` / `.failed` / `.sent` (`FilesSession.tell`: a sticky toast, `TransferProgress.systemNotice` when not in front); `FilesSession.confirmClose` in `AppModel.close(tab:)`, `closeWarning` in the quit question. `AppModel.hourly` (a timer in AppMain, 30 s after a wake): the backup that is due, `Updates.checkIsDue`. `RemoteFiles.nameOnServer` and the RDP helper's `compose.c` (names in NFC; the server's own spelling when it has the file). `Settings.keepPlaces` in a restore into an open file. `RdpClipboard.progress` updates a card on screen also for quiet sets.
- **1.2-beta2 (not checked on a Mac):** the tree's pencil on the selected row only, its tap a `highPriorityGesture` (a Button inside the row waited out the row's double-click gesture).
- **1.2-beta1 (not checked on a Mac):** RdpClipboard: the Download card (`.offer`) counts down `offerSeconds` (10 s; paused under the pointer, `hoveredCard`) and is dismissed; dismissed sooner when the same server copies text or an image (`dropWaitingOffer`) or the Mac clipboard changes by the user (`check`); a cross = Not Needed; `download` turns the card into progress at once. TreeRow: the toolbar's pencil at the row's end under the pointer (connections and folders) → `model.edit`.
- **1.1-beta10:** `Node.addressToCopy` (core, tested): the address, with ":port" when the port is not `defaultPort`, IPv6 in brackets — used by "Copy Address" in the tree; the SSH item is "Connect (New Session)".
- **1.1-beta9 (not checked on a Mac):** `TreeContextMenu` in the owner's order (copy user / password / address — connect — rename, duplicate — delete — documentation, Edit…; a folder: Edit… last), `AppModel.copyAddress`; `TabMenuBuilder` without the copy items and Edit….
- **1.1-beta8:** the docs line of the log is short (result, seconds; not-downloaded files only when any).
- **1.1-beta7 (not checked on a Mac):** "File types" is a row + "Change…" (NSAlert with a field; a text field in the Settings window took the first responder at every open); `DocSearch.maxFileSize` 1 MB; one rule for any number of files with the password: those with the address too alone, else the password ones then the address ones (a lone password-only file no longer opens at once when files with the address exist).
- **1.1-beta6 (not checked on a Mac):** setting `docsTypes` ("txt, md"; empty: every text file; `DocSearch.types` parses it, `candidates(in:types:)` filters by it), a field in Settings → General → Documentation saved on Return or when left; no file with both: the password-only files first, then the address ones (the owner's order). Measured by the owner on beta5: 0.11–0.17 s, walk 0.04–0.06 s.
- **1.1-beta5 (not checked on a Mac):** `DocSearch.candidates` walks with opendir/readdir, a depth at a time on all cores, lstat only for files whose type may be text (`packageTypes` for folders not entered); one pass per file finds the password and the address (text or path: `Candidate.inside`); `Found.matches` (`Match`: url, password, address) — several with the password and none with the address: the files with the address among the others first, then the password-only ones; `DocsSheet` rows show why. Measured by the owner on beta4: walk 0.77 s of 0.85 s, 11 108 files.
- **1.1-beta4 (not checked on a Mac):** several files → `DocsSheet` (`model.docsChoice`, a SwiftUI List with `contextMenu(forSelectionType:primaryAction:)` for the double click, newest first: `DocSearch.newestFirst`); notice after 0.25 s; 256 KB limit; `candidates` walks each folder once by the folders' paths (no per-file path work), `Report.seen` / `walkSeconds` in the log. Measured by the owner on beta3: 5388 text files, 74.2 MB, 0.98 s.
- **1.1-beta3 (not checked on a Mac):** `DocSearch.search` → `Report` (files, bytes, seconds, not downloaded): `concurrentPerform` over the files, one encoding per file (`encoding(of:)`), memchr + memcmp, the address only where needed, `skippedTypes`, 512 KB limit, dataless (cloud, not downloaded) files skipped by `st_flags`; `Docs.open` logs the numbers and shows a busy notice after 0.5 s. The owner measured 5 s on beta2 (2–3 thousand files, a cloud folder, all downloaded).
- **1.1-beta2 (not checked on a Mac):** "Open Documentation": `DocSearch` (core, tested: by the password, several narrowed by the address, else by the address; bytes in UTF-8 / UTF-16 / Windows-1251, files up to 5 MB, nothing cached), settings `docsEnabled` (off) and `docsFolders`, `Docs.swift` (search off the main thread, NSAlert with a pop-up for several files, TextEdit when macOS has no program), first item of `TreeContextMenu`, Settings → General → Documentation.
- **1.1-beta1 (not checked on a Mac):** `VaultStore.restoreFile(_:password:)` (another place: the password files beside the chosen file are tried, only read, the derived key not cached) shares `restoreIntoOpen` with `restoreBackup`; Settings → Backups first row "Restore from File…"; tree empty-space menu "Lock dragging" (`treeDragLock`); workflow `check-macos26.yml` (built as the release is; the retry covers it; since 17.12 started by hand only, before a release for everyone).
- **0.96 (not checked on a Mac):** `MacField` hosts `NativeTextField` (NSTextField / NSSecureTextField, `FocusTextField` reports focus and takes the keyboard once); Return / Esc go to the window through `EnvironmentValues.editorKeys`; connection window 560 pt.
- **0.95 (not checked on a Mac):** `MacField` text explicitly leading (the grouped Form right-aligns fields); folder window 450 pt, connection window 630 pt, no own gap above the Form.
- **0.94 (not checked on a Mac):** update download with progress (`ProgressDownload`, `Toast.Bar`, `AppModel.updateToast`, Dock bar through `TransferProgress.appUpdate`); Settings hints in their item's row (`Hinted`), section-wide hints in the header (`SectionTitle`); properties windows' cards are sections of a grouped `Form` (`EditorForm`, `EditorCard` = `Section`); hints `.subheadline` (11 pt) everywhere.
- **0.93 (not checked on a Mac):** import never changes the VPN of existing folders/connections; new ones keep the file's VPN only when this Mac has one of that name (`Rdm.build(localVpns:)`, `ImportResult.missingVpns`, `Rdm.missingVpns` for the import window); "Classic macOS" and a light-to-dark hint under both color pickers; `retry-public-release.yml` reruns a release-for-everyone build GitHub dropped for want of a machine.
- **0.92 (not checked on a Mac):** Restart after an update quits through `perform(terminate:afterDelay:0)` (0.90 – 0.91 called `terminate` inside a main-actor task while `applicationShouldTerminate` waited on another task → hung); the swap script runs in its own process group (`set -m`), ignores HUP/TERM, logs to `update.log`, reopens the old app on any failure.
- **0.91 (not checked on a Mac):** package and product `Orkestro`, entry point `AppMain` (`AppMain.swift`), queues `orkestro.*`, window frame `OrkestroMain`, artifact `orkestro-dmg`; `VaultPaths.orkestroX` and `carryOver` removed (the owner: everyone has moved).
- **0.90 (not checked on a Mac):** the app is named Orkestro (folders `~/Documents/Orkestro`, `~/Library/Application Support/Orkestro`, log `~/Library/Logs/Orkestro/orkestro.log`; `VaultPaths.carryOver` copies the Orkestro X folders once; the Electron copy offer removed); in-app update (`Updates.install`: download, `UpdateCheck.sha256(in:file:)` checked, staged beside the app, swapped by a script on quit); `Sessions.enterPassword` after an auth error; backup names a millisecond on when taken; `TabFit` in the core with tests; "Color". The "## 1.0" notes are written; the release for everyone refuses without them.
- **0.89 (not checked on a Mac):** colour sets white, menu, finder, lightGrey (#ECECEC, "Like classic macOS"), macos — no "custom" (migrated to the default); `TabColors.activeOutline` fixed, no Outline item; styles named Flat, Cards, Capsules; new defaults iconColor 0, tabSize compact, tabColors macos, pageColors menu, toolbar of five; hints inside the cards; the custom icon colour in a dashed ring.
- **0.88 (not checked on a Mac):** `TabStripLayout` caps the longest tabs at one common width (variant V), exact widths otherwise; arrows ‹ › when even the least widths overflow (`onScrollGeometryChange` keeps the offset); tab names and icons the label colour in every style, the arc `Color.secondary`; round close highlight; `AppModel.open` reconnects an ended tab of the connection when it has no live one.
- **0.87 (not checked on a Mac):** `TabStripLayout` (tabs by name, shrink in proportion down to their least width, then the strip scrolls) instead of a fixed-size stack; `ScrollViewReader` scrolls to `activeTabId`; square and rounded: the active tab is the row's full height (`compactBar` = whole row).
- **0.86 (not checked on a Mac):** the line under the tab bar is `DialogColors.tabBarBottomLine` (light #BCBCC0, dark the system separator) instead of `Divider()`.
- **0.85 (not checked on a Mac):** square and rounded: no grey bar; the row takes `tabColors` as flat does, the active tab a shape 2 pt inside it with the outline; `tabCapsuleColors` / `tabCapsuleColor` no longer read, `TabColors.bar` gone.
- **0.84 (not checked on a Mac):** square and rounded: the bar to the strip's end with the VPN indicator inside (`TabBackgrounds` behind the whole strip, `tabsEnd` = the scroll view's width), a separator after the last tab.
- **0.83 (not checked on a Mac):** `tabOutline` ("step" #BCBCC0, "lighter" #C7C7CC default, "lightest" #D1D1D6) — `TabColors.outline(in:)`, Settings → Tabs → Outline for square and rounded; `ColorPanelLink.open` clears the shared panel's target before setting the start colour.
- **0.82 (not checked on a Mac):** app menu About → Settings → Check for Updates → Services → Hide → Quit (About out of Help); square and rounded: the active tab is the bar's full height with its corners and a 1-pt `TabColors.activeOutline` (#AEAEB2) outline in the light theme.
- **0.81 (not checked on a Mac):** Background → Color (`pageColors` / `pageColor`, default "finder") gives `TabColors.page` for every style; Tabs → Colors edits `tabColors` (flat) or `tabCapsuleColors` (square, rounded) — `TabColors.colorsKey(forStyle:)`; the detail column's background is the page colour under the tabs and the strip colour behind the toolbar row. `toolbarIconSize` removed (icons 17 pt).
- **0.80 (not checked on a Mac):** `tabStyle` "flat" / "square" / "rounded" (`TabColors.styles`, `isBarStyle`, `style(in:)`); saved "square" → "flat" once (`defaultsVersion` 2). `tabSize` only picks the row (toolbar or not); `setTabSize` / `tabStyleNormal` / `finderCompact` removed. `TabColors.current`: flat — strip = set; square/rounded — white strip, `page` = set's strip, `bar` = `tabCapsuleColors` / `tabCapsuleColor` (default "macos"). `TabBackgrounds.compactBar(row:)` = row − 4. Company in the corner in the regular size, after the name in compact.
- **0.79 (not checked on a Mac):** `helper.c` no longer sends FreeRDP's blank (white-filled) screen buffer: `ork_post_connect` sends only SIZE, `ork_desktop_resize` sends SIZE only for a new size (FreeRDP also calls it when the graphics pipeline starts). FRAME now comes only from `ork_end_paint`, the server's drawing. `RdpSession.hasPicture` keeps `ConnectingOverlay` until the first FRAME.
- **0.77 (not checked on a Mac):** "Size" first; `Settings.setTabSize` (compact: `tabStyleNormal` keeps the style, "rounded", colours "finderCompact"; normal: the kept style, "finder"); `TabColors.setName(in:)` / `current(_:)` — compact always "finderCompact", normal never; Colors hidden in compact, `normalSets` in normal. Compact: the company after the name ("name · company", grey) in `TabChip`, no corner label. 0.78: `toolbarIconSize` 13–17 pt (Settings → Appearance → Toolbar → Icon size, temporary: the owner picks the compact size's icon size, then it is fixed and the item removed); `compactToolbar` removed. In 0.78 the RDP code of 0.75 – 0.76 was removed (the owner's choice) but the black background of `RdpCanvasView`: no `hasPicture`, no `emptyFrameNext`, no black backgrounds of the picture layers, no redraw on a new size.
- **0.76 (not checked on a Mac):** compact = only the toolbar taken away (`MainWindow.applyTabSize`); the strip stays a title bar accessory (a `.leading` accessory can't make the title bar taller, per AppKit's documentation), so the row is a plain title bar's height; `TabBackgrounds.compactBar(row:)` fits the capsule (28 pt at most, equal gaps), the capsule ends at the last tab. 0.75's overlay over the content got no left clicks (macOS 26 issue, FB18201935 on Apple's forums). RDP: `emptyFrameNext` skips the helper's empty frame after each `size`; `hasPicture` waits for the first real frame after "connected"; RDP view background black.
- **0.75 (not checked on a Mac):** `tabSize` "normal" / "compact" (`AppModel.compactTabs`). Compact: `MainWindow.applyTabSize` takes the toolbar away and hides the title bar accessory (`StripAccessory.setHidden`); `ReadyView` draws `WindowStrip(inTitlebar: false)` over the window's top at `bar.x` (right of the zoom button), 34 pt (`AppModel.compactRow`), and pads both columns by the difference to the title bar (`titlebarHeight`). `TabBackgrounds` draws one capsule (`compactBar`, border `compactBarBorder`), the active tab inset 2 pt, 16-pt lines `compactSeparator`. Colour set "finderCompact" (`TabColors.bar`, `barBorder`); `TabColors.set(forSize:)`. RDP: `RdpSession.hasPicture` keeps `ConnectingOverlay` until the first `frameEnd` (5 s at most); picture layers black.
- **0.73 (not checked on a Mac):** the light theme's strip and active tab come from the `tabColors` setting (`TabColors` in the core: "menu" #F7F7F7, "finder" #F1F2F2, "lightGrey" #EFEFEF, "macos" #E8E8E8 — the default —, "custom" with `tabStripColor` and `tabActiveColor`; the sets of 0.72 that are gone become "macos" when a file is opened). The active tab is white with a 1-pt line on each side (`DialogColors.tabActiveSide`: since 0.74 the system separator over the strip's colour, as the long line under the strip; none on the left of the first tab at the sidebar), an outline when rounded. `DialogColors.page(colors)` gives Home, the connecting screen and "Session ended" the strip's colour in the light theme.
- **0.55 and 0.56 are not checked yet.** 0.58: light theme back to the colours of 0.54 (strip `DialogColors.tabStrip`, active tab tinted with the accent colour; 0.59: the capsule outlined in it; the square tab underlined), dark theme as in 0.56, "square" the default; a rounded tab is as tall as the row less `capsuleInset`. Tab styles: the `tabStyle` setting ("rounded", the default, or
  "square"), drawn by `TabBackgrounds` in `TabBarView.swift` (`capsuleInset`,
  `DialogColors.tabSelected`). "Not checked on a Mac": both styles in both themes.

## Put off (the owner's decisions)

- Server checks (SSH key, FTPS and RDP certificates) stay off by default.
- Later: rewriting the commit history (real names in old commits); locking with the master
  password (manual, on sleep), changing it; Developer ID signature and notarization; a licence;
  a sandbox for the RDP helper; a limit on the RDP frame queue; FreeRDP built from pinned sources; the key in the Keychain.
- Not taken: quarantine for downloaded files, the SSH loop's polling, a clipboard per RDP
  session, the terminal's clipboard write (OSC 52) as a setting, uploads through a temporary
  name, TLS only when NLA is off (old servers), binding each encrypted password to its
  connection (changes the file format).

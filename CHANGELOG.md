# Changelog

## 2027.01.01.1 — 2027-01-01

- Show launch times in the 2026.12.30.1 update window
- Show unfinished torrents below 100% by rounding progress down
- Show sidebar folders as a collapsible tree and add a Location column (#60)
- Add View ▸ Show Folder Tree to switch back to the flat folder list

## 2026.12.30.1 — 2026-12-30

- Connect while the window is being built, for a faster launch
- Ask for the first torrent list alongside the handshake at launch
- Ask for torrent lists as tables, and wait for slow daemons at launch
- Leave torrent hashes out of the first list and fetch the rest right after
- Load the list in three passes, then refresh only what changed
- Refresh the whole list after an action even when a refresh was running

## 2026.12.27.2 — 2026-12-27

- Release scripts: notarize from a keychain profile, no 1Password needed over SSH
- Add the missing 2026.12.27.1 update summary
- Serve the update feed and README images from GitHub Pages

## 2026.12.27.1 — 2026-12-27

- Show the previous two releases' notes in the Sparkle update window
- Fix the 2026.12.19.2 update summary, which wrongly described a docs-only change as an app change
- Show the two previous releases' notes in the 2026.12.19.2 update window
- Say the 2026.12.19.2 settings change was in the docs, not the app
- Multi-select sidebar filters with Command-click and Shift-click (#59)
- Show a status icon before each torrent's name
- Make the labels sidebar test independent of the other sidebar tests
- Make status icons a View menu option that matches the sidebar symbols
- Redesign progress bar with tinted glass fill and seeding ratio
- Make seed ratio progress a View menu option
- Split the status bar at the sidebar divider
- AGENTS.md: document the View menu options and split status bar
- Record the decisions on the #58 UI changes
- Docs: describe the status icons, progress bar options and split status bar
- Screenshots: seed the current Kali release (2026.4)
- Credit chyiz in the release thanks
- Update the docs screenshots for status icons and the new progress bar

### Thanks

- Thanks @chyiz for: Multi-select sidebar filters with Command-click and Shift-click (#59); Show a status icon before each torrent's name; Redesign progress bar with tinted glass fill and seeding ratio; Split the status bar at the sidebar divider.

## 2026.12.19.2 — 2026-12-20

- Update the decisions list: labels ported, folder rules and watch folder won't do
- Keep the Labels sidebar section expandable while collapsed
- Add a docs site and refresh the README, with screenshots from a Linux-distro test daemon
- Pixelate peer addresses in the screenshot script itself
- Fix the docs Install layout, say 3.00 and later, and call it a server instead of a daemon
- Docs: fold the server settings reference into the Settings page, leaving two pages: Servers and Settings
- Link the docs from the Sparkle update and the GitHub release notes

## 2026.12.19.1 — 2026-12-19

- Document the Homebrew install and add the app's data folder to the cask's zap list (#52)
- Select the name without its extension in the rename sheet (#54)
- Simplify the rename-sheet selection: no field subclass, no extra RPC, tested range
- Add opt-in torrent labels: sidebar group, optional column, Add/Remove Label…
- Complete label names from the labels already in use when adding a label
- Make labels setting-free: fetch them only while something shows them, and show them in the Info tab
- AGENTS.md: document labels
- Credit gerrydoro and VyacheslavMitin in the release thanks

### Thanks

- Thanks @gerrydoro for: Document the Homebrew install and add the app's data folder to the cask's zap list (#52).
- Thanks @VyacheslavMitin for: Select the name without its extension in the rename sheet (#54).

## 2026.12.07.1 — 2026-12-07

- Remove the Span coding-hooks write-up
- Tell users of pre-JSON-RPC 4.1 betas to update, and record why I don't support them
- Add server blocklist settings and Update Blocklist, with a warning that they are not protection

### Thanks

- Thanks @x-plora for: Add server blocklist settings and Update Blocklist, with a warning that they are not protection.

## 2026.12.05.1 — 2026-12-05

- Ask for the notarization key at the start of a release
- Wait for 1Password instead of failing when the release commit can't be signed
- Revise macOS version and Hazel information in docs
- Share a ready-made Route Torrents shortcut for folder routing
- Target macOS 27 and later in the folder-routing guide and drop the Hazel caveat
- Link to Hazel in the folder-routing guide
- Add an Added (Relative) column showing how long ago each torrent was added
- Add an optional setting to smooth transfer speeds in the torrent list
- Add Server ▸ Statistics (⌘Y) showing the daemon's transfer totals
- Add optional notifications when downloads finish, naming each torrent
- Explain what speed smoothing does under its checkbox in Settings
- Turn off Sparkle in Debug builds so a local build is never replaced by a release
- Skip detail-tab fetches while the app is hidden, and load peers by torrent hash
- Document the newly ported features and Debug-only test hooks in AGENTS.md
- Add docs/DECISIONS.md explaining which features were skipped or deferred, and why

### Thanks

- Thanks @x-plora for: Add an Added (Relative) column showing how long ago each torrent was added; Add an optional setting to smooth transfer speeds in the torrent list; Add Server ▸ Statistics (⌘Y) showing the daemon's transfer totals; Add optional notifications when downloads finish, naming each torrent; Turn off Sparkle in Debug builds so a local build is never replaced by a release; Skip detail-tab fetches while the app is hidden, and load peers by torrent hash.

## 2026.12.03.2 — 2026-12-03

- Add Remaining, Seeding Time and Last Activity columns and copy file paths from the Files tab
- Group the column header menu by topic and keep it enabled with no torrent selected
- Add File ▸ Import and Export Server Profiles, including from the old transgui.ini
- Add a folder-routing example: pick a download folder by rule from Downloads
- Move the folder-routing guide to docs/FOLDER_ROUTING.md

### Thanks

- Thanks @x-plora for: Add Remaining, Seeding Time and Last Activity columns and copy file paths from the Files tab; Add File ▸ Import and Export Server Profiles, including from the old transgui.ini.

## 2026.12.03.1 — 2026-12-03

- Translate the #38 changelog entry to English
- test: keep the AppleScript test's app out of the checkout and ~/Documents
- docs: keep the app under test out of ~/Documents
- Use JSON-RPC 2.0 with Transmission 4.1 and later, falling back to the legacy protocol (#49)
- docs: describe the JSON-RPC 2.0 negotiation and the RPC matrix
- Add Russian and Ukrainian translations
- docs: new strings need Russian and Ukrainian entries
- docs: number the translation gotcha
- test: wait for the AppleScript results instead of sleeping once
- Add German, Spanish, French and Japanese translations
- test: finish waiting on state in the AppleScript script
- docs: point the translation note at the tested language list
- Add Simplified Chinese and Brazilian Portuguese translations
- Fix removal hitting the wrong server, and confirm Remove + Data only once
- Fix rename and move acting on the wrong server after a switch
- Keep row-menu actions on the rows the menu was opened for
- Drop the old server's torrents when Settings reconnects, and ignore late replies
- Don't add to a different server than the Add sheet was opened for
- test: row-menu pinning and clearing on a reconnecting save
- refactor: keep the menu's server with its rows, share the list reset, ignore more late replies
- test: Files tab clears on reconnect, and a closed row menu leaves no shortcut
- Keep Files-tab menu actions on the files the menu opened on
- refactor: pin the targeted file nodes once and derive the rest
- Mark errored torrents, offer to clear an empty search, and improve VoiceOver and keyboard access
- Thank contributors by handle and invite translation help in release notes

### Thanks

- Thanks @x-plora for: Use JSON-RPC 2.0 with Transmission 4.1 and later, falling back to the legacy protocol (#49); Add Russian and Ukrainian translations; Fix removal hitting the wrong server, and confirm Remove + Data only once; Mark errored torrents, offer to clear an empty search, and improve VoiceOver and keyboard access.

### Translations

Human fixes and additions for the languages added in this release (Russian, Ukrainian, German, Spanish, French, Japanese, Simplified Chinese, Brazilian Portuguese) are encouraged and welcome. The translations are machine-generated, so native speakers can make them sound right. Send a pull request or an issue with the corrected strings.

## 2026.11.29.1 — 2026-11-29

- Link releases on shipped PRs
- Remember the last chosen folder when adding torrents (#38)
- Only prefill the Add folder with a recent folder the current server uses

## 2026.11.27.1 — 2026-11-27

- Update the shared Homebrew tap from the release script
- Make links in the info pane clickable (#37)
- Fix info-pane links vanishing after a comment changes between polls

## 2026.11.16.1 — 2026-11-16

- Release skill: name the repo when looking up the release URL
- Race all hosts at startup instead of probing the last-good host alone first
- Move Torrent Properties from a window to a detail-pane tab
- Allow Move… on a multi-torrent selection
- Add a sortable Completed column
- Remove Properties… menu items (now a detail-pane tab); use adaptive date cell for Completed

## 2026.11.15.3 — 2026-11-15

- Create paseo.json
- Add Torrent ▸ Properties… window (⌘I) for per-torrent speed, seeding, peer and tracker settings
- Release skill: check in and fast-forward pending work to main first

## 2026.11.15.2 — 2026-11-15

- Fix standalone server toolbar outline and icon-only sizing

## 2026.11.15.1 — 2026-11-15

- Use native toolbar groups across supported macOS versions
- Trim toolbar groups PR to the agreed scope
- Show the server name without the group outline
- Add release-quiet make target for agent-driven releases
- Add /release skill that runs make release-quiet
- Release skill: allow unpushed local commits
- Rename release skill to release-transgui

## 2026.11.08.2 — 2026-11-08

- Sort the transfer list on multiple columns, Mac-style
- Show Finished for torrents stopped at their seed limit

## 2026.11.08.1 — 2026-11-08

- Rename CLAUDE.md to AGENTS.md
- Add sortable Priority column to the transfer list (#31)
- Add optional peer Country column backed by a downloadable DB-IP Lite database (#31)
- Checkmark current priority in torrent/file context menus; make DB-IP credit links clickable
- Explain peer flag letters in a tooltip on the Flags column
- Mark current priority via submenu delegate instead of menu validation
- Test Priority column text and sort order (#31)
- Test peer-country setting checkbox and DB-IP attribution links (#31)
- Update AGENTS.md
- Update AGENTS.md for Priority column, peer countries, flag tooltip and priority menu marks

## 2026.11.03.1 — 2026-11-03

- Send custom headers over plain HTTP only to real loopback; warn about plain HTTP (#28)

## 2026.11.02.1 — 2026-11-02

- Reach a daemon behind Cloudflare Access: browser sign-in and custom headers (#26)
- Harden Cloudflare Access sign-in and custom header handling
- Rework the Settings window layout and tuck Access Proxy away

## 2026.10.30.1 — 2026-10-30

- Add sortable Error column to the transfer list (#25)
- Request only the torrent fields that visible columns and tabs need
- Make fixture tests real and the fixture gate strict
- Read live-test credentials from the native preferences store
- Add live test for the second N5 LAN address
- Make the N5 LAN-address live test pass when either address answers
- List release notes oldest-first

## 2026.10.27.1 — 2026-10-27

- Settings bug-bash fixes: port validation, id-keyed state, safer saves
- Settings: equal-height footer buttons, Default on the trailing edge
- Settings: text Default button; explain the .torrent deletion setting
- Settings: Make Default button, Test Connection in the form, one Revert
- Never reset Settings over unsaved edits on reopen
- Document the unified Settings window
- Keep the active server across a rename
- Unify Settings: sidebar with General and per-server tabs
- Add settings tiers, per-server saving and the apply plan
- Give each server a stable id
- Add Server Options window and bandwidth groups
- Polish native toolbar customization and menu updates
- Add native Server Options and grouped toolbar controls

## 2026.10.24.2 — 2026-10-24

- Label the status-bar speed graph and open the speed menu on click

## 2026.10.24.1 — 2026-10-24

- Add speed-limit control and global speed readout

## 2026.10.22.1 — 2026-10-22

- Add sortable Uploaded column (#21)

## 2026.10.18.1 — 2026-10-18

- Show free space for the folder in view, not just the default dir (#20)
- Show release summary at top of Sparkle update dialog
- Appcast: update signatures/lengths for re-uploaded clean release zips

## 2026.10.11.1 — 2026-10-11

- Notarize: strip AppleDouble entries from release zip
- Add one-sentence release summary to GitHub release notes

## 2026.10.10.1 — 2026-10-10

- Piece map: add Settings > General toggle (showPieceMap), tests for gate and checkbox
- Bound TorrentPieces.pieceCount by the bitfield to prevent a hostile-daemon hang
- Info tab: add piece map row (classic bar + per-piece map), port of legacy pbDownloaded

## 2026.10.02.1 — 2026-10-02

- Detail tabs: tick tracker countdown, share header sort cycle with Files, order overlapping file fetches
- Trackers/Peers tabs: extract cell text, sort cycle and reselect helpers; add tests
- Trackers tab: sortable per-tracker status table in the detail pane (#17)
- Files tab: handle header-click sorting via the NSOutlineView data-source method
- Files tab: expand all top-level folders, folders-first setting, Name sort toggles A-Z/Z-A
- Files tree lists folders before files when sorted; Peers tab shows peer count
- Peers tab: sortable peer table in the detail pane (Info/Files/Peers)
- Files tab: directory-tree view (NSOutlineView)

## 2026.09.29.4 — 2026-09-29

- remove view settings from settings screen, control them from view menu or toolbar

## 2026.09.29.3 — 2026-09-29

- Open Settings on the Servers tab on first launch
- Split title bar and button labels, fix toolbar search and server item bugs

## 2026.09.29.2 — 2026-09-29

- Sync toolbar display mode with layout, drop tabbing, clear sidebar on server switch
- Address PR #15 review: DRY popup/layout logic, View menu, drop retargeting, tests
- Document title bar, toolbar layout, and server UX
- Use outline symbols for toolbar actions
- Add View menu with toolbar size options
- Add title bar server dropdown and toolbar size
- Add ⌘1–⌘0 shortcuts for switching servers
- Allow reordering servers in Settings
- Add Manage Servers… to the Server menu

## 2026.09.29.1 — 2026-09-29

- Files sort: extract testable TorrentFileSort, add unsorted third click, fix stale comment
- Make Files tab columns sortable (#14)
- lossless compress other image files

## 2026.09.27.1 — 2026-09-27

- compress replacement dock icon
- Show the classic freeform icon in the Dock and Finder (escape squircle jail)
- Update server menu items in-place when the server list is unchanged
- Add AppleScript-driven test coverage and test-isolation launch hook

## 2026.09.25.2 — 2026-09-25

- Add AppleScript support for torrents, preferences, and menu actions
- Settings polish: no reconnect on General edits, General tab first, clearer handler labels
- Split Settings into Servers/General tabs; fix cross-pane dirty bug
- Accept smb:// URLs as path-mapping targets (issue #12)

## 2026.09.25.1 — 2026-09-25

- Add magnet/torrent link handling, clipboard pickup, and default-app registration (#11)

## 2026.09.22.1 — 2026-09-22

- Collapse remove-torrent-file setting to a single 3-way choice
- Add option to remove .torrent files after adding (#10)

## 2026.09.17.2 — 2026-09-17

- Fix concurrency/correctness bugs; add Docker Transmission test fixture

## 2026.09.17.1 — 2026-09-17

- Broaden RecentFolders test coverage; fix whitespace-only entry leak
- Share destination-folder history between Add and Move dialogs
- Remember recently-used destination folders when adding torrents
- Add Seeds and Peers columns to the main torrent list
- Show real recheck progress instead of stale percentDone while checking
- Refactor README.md for improved formatting
- Auto-document zip SHA256 and code signature in release notes

## 2026.08.25.1 — 2026-08-25

- Always show the active server name in the window title
- Add Help menu with searchable menu items and GitHub link
- Add Reannounce action and DRY up simple per-selection RPC actions
- Fix Move Torrent to move all selected torrents, not just the first

## 2026.08.10.1 — 2026-08-10

- Add a "move data" checkbox to the Move Torrent sheet

## 2026.07.24.1 — 2026-07-24

- Give the live client a real operational timeout instead of the probe timeout
- Rewrite the 2026.07.08.1 changelog section as user-facing feature bullets

## 2026.07.08.1 — 2026-07-08

- Drag a torrent (or a file in the Files tab) straight out to Finder to copy it locally — shows Finder's native copy progress, and warns you if a file can't be dragged (no path mapping configured, not mounted, or blocked by its own file permissions).
- Delete/⌫ now removes the selected torrent(s), with the same confirmation as the toolbar Remove button — Cancel is the default so a stray Return never removes anything.
- Quick Look (Space) previews the selected file without leaving the app, from both the torrent list and the Files tab.
- Added "Copy Magnet Link" to the torrent context menu.
- Settings window redesigned: no more tabs — General and Server Settings are both visible at once, with Test Connection/Save Server anchored under the server form, and the window now remembers its position between opens.
- Accessibility: VoiceOver now announces toast messages, respects Reduce Motion, and reads torrent progress bars as progress indicators.
- Added an auto-check-for-updates preference, with a first-run prompt.
- Fixed a path-mapping bug that could resolve a remote path to the wrong local folder when two mappings overlapped.

## 2026.07.06.1 — 2026-07-06

- Screenshots for readme
- Fix .torrent opened at cold launch being dropped before the window loads

## 2026.07.03.1 — 2026-07-03

- Reformat asset catalog JSON and unwrap a CLAUDE.md line
- Fix reconnect-endpoint ambiguity and spinner flicker in RefreshController
- Add Browse… button to Move dialog with remote path reverse-mapping
- Remove hard wrapping from markdown files via oxfmt
- Disable hard wrapping for markdown files in .editorconfig

## 2026.06.30.2 — 2026-06-30

- Stop full reloadData() on every poll disrupting double-click

## 2026.06.30.1 — 2026-06-30

- Wire up double-click to open in the Files tab
- Fix Sparkle download URLs: GitHub sanitizes spaces to dots in asset names

## 2026.06.29.1 — 2026-06-29

- Add Copy Name / Copy Remote Path actions and ⌘⇧M for Move
- Show one decimal place on progress % when the column is wide enough

## 2026.06.28.2 — 2026-06-28

- Add Sparkle 2.x in-app auto-updater
- Persist detail tab selection and Files column widths across launches
- Color file progress bars green at 100%, accent otherwise

## 2026.06.28.1 — 2026-06-28

- Add file rename to the Files pane
- Preserve files-table focus and selection across refreshes
- Standardize torrent keyboard shortcuts

## 2026.06.26.2 — 2026-06-26

- Add GitHub link to About panel and Check for Update menu item
- Sort Move dialog location list alphabetically

## 2026.06.26.1 — 2026-06-26

- Add recent-directory combo box to Move dialog

## 2026.06.24.1 — 2026-06-24

- Add make help default and dev/run/clean targets
- Speed up cold first refresh, especially over LTE
- Add manual refresh via Server menu (⌘R) and idle-dot click
- Show aggregate stats in Info pane for multi-torrent selection
- Enable standard macOS toolbar customization

## 2026.06.23.1 — 2026-06-23

- makefile
- Add Torrent menu with keyboard shortcuts mirroring the context menu
- Add Return-key rename shortcut for single selection in torrent table
- README: add app icon at the top for visual flare
- Add welcoming README, CONTRIBUTING, and Code of Conduct
- release.sh: target the fork explicitly with gh --repo

## 2026.06.19.1 — 2026-06-19

- Add Developer ID signing, notarization, and release automation
- README: rewrite for the native macOS app
- Flatten macapp/ to repo root
- Remove legacy Lazarus/Pascal codebase; preserved on legacy-pascal branch
- Use PlaceholderTextView and clear default host
- Docs: write-up recommending against installing Span coding hooks
- Native: replace Info-tab text block with a copyable InfoGridView
- Native: persist search match mode across launches (default Exact)
- Native: double-click opens locally, centered click-dismiss toast, crisp small icons
- Native: per-server remote→local path mappings (Reveal in Finder / Open)
- Native: File ▸ Close (⌘W) so the Settings window closes with the keyboard
- Native: multi-host UX — 2-line host field, newline split, per-host Test Connection
- Docs: multi-host failover (context 09, CLAUDE.md)
- Native: multi-host failover (comma-separated candidates per server)
- Docs: hostnames/ATS, Test Connection + Save fixes, SettingsEditor tests (context 08, CLAUDE.md)
- Native: Save is click-only (not Return default) to avoid accidental saves
- Native: ATS exception for HTTP hostnames + Test Connection dialog fix + SettingsEditor tests
- Native: live Save enable + Test Connection uses current field text
- Native: move Save/Test Connection buttons inside the Settings tab box
- Native: Settings Save button, Test Connection, default-server popup at top
- Docs: native prefs + Settings window + tests (context 08, macapp CLAUDE.md)
- Native: XCTest unit tests (53) + testable PreferencesStore
- Native: Application Support preferences store + Settings window (replaces JSONC)
- Native: column h-scroll, status tints, window-frame persistence
- Native: drop locale separator in middle Added-date form
- Native: round-06 multi-server + UX polish
- Docs: mark 05 native-followups-2 done; note folder label sort
- Native: sort sidebar folders by displayed label, not full path
- Docs: record 05 native-followups-2 done in macapp/CLAUDE.md
- Native: preserve sidebar scroll across polls + reorderable sections
- Native: ETA '—' for completed torrents + merge folder-dupe locations
- Native: add asset-catalog AppIcon so the Dock tile renders
- Docs: index the 05 native-followups-2 plan in macapp/CLAUDE.md
- Docs: record native follow-ups done; label filtering dropped
- Recolor app icon handle to Finder blue, modern icns
- Show "Connecting…" instead of an error during first connect
- Disambiguate sidebar folder filter labels
- Add sortable Ratio-Limit column to the torrent list
- Add Ratio-Limit column model fields and display
- Docs: point CLAUDE.md at the numbered .context plan series
- Docs: mark feature-ranking items done; update macapp/CLAUDE.md status
- Persist window, split, column, and sort state
- Polish the Info detail tab
- Aggregate status bar + free-space display
- Column customization + list polish
- Add source-list sidebar with status / tracker / folder filters
- Add torrents: .torrent file, magnet/URL, drag-and-drop, Dock drop
- Add Files tab: per-file list with wanted toggle + priority
- Add verify, queue, priority, remove actions + fuzzy/exact search toggle
- Add macapp/CLAUDE.md; remove TODO.md (backlog moved to .context)
- Add feature backlog (TODO.md) for the native macOS app
- Add toolbar search bar that filters the torrent list
- Add native macOS Swift/AppKit MVP (macapp/)
- ignore context
- [ci-skip] Update README.md
- Building RPM installation package for Fedora 41+ (#147)
- Development version is now 5.18.9.f

---
title: Server settings reference
---

# Server Settings

Server settings live in the one **Settings** window (⌘,), under each server in the sidebar. Open the active server's settings with the **Server Settings** toolbar button (after Speed Limits) or **Server → Server Settings…** (⌥⌘,); both open the tab you used last for that server. **Server → Manage Servers…** opens its Connection tab, and **Edit Presets…** in the speed menus opens its Speed tab with the presets focused. Any server can be edited, not only the active one; a server other than the active one connects with its own client and is labelled "Not the active server".

The server tabs expose 52 writable session fields in Transmission 4.1.4, including the deprecated µTP fallback. Older servers keep supported controls; missing capabilities are disabled.

| Tab | Stored | Controls |
| --- | --- | --- |
| Connection | this Mac | Name, hosts (fallback list), port, HTTPS, RPC path, credentials, Cloudflare Access sign-in, custom headers, path mappings |
| Transfers | server | Default folder and automatic start; seeding ratio and idle limits; download/seeding queues. Collapsed: incomplete-files folder, `.part` naming, sequential download, stalled torrents |
| Speed | server + this Mac | Regular limits and turtle-mode limits; **Menu presets** (this Mac). Collapsed: schedule, bandwidth groups (**Manage Groups…**) |
| Network | server | Peer port, random port, port forwarding, **Test Incoming Port**. Collapsed: encryption, peer limits |
| Advanced | server | Peer discovery (PEX, DHT, LPD, transports/µTP), deleting added .torrent files, cache and request queue, RPC brute-force protection. Collapsed: default trackers, server scripts, blocklist |

Every group heading is tagged **Stored on the server** (shared by every client of that daemon) or **Stored on this Mac**. Essential settings sit at the top of each tab; common groups below them start collapsed, as do Default trackers, Server scripts and Blocklist on the Advanced tab. Groups remember whether they're open. A setting always shares its group with the setting it depends on.

Paths refer to the server's filesystem. Changing the download folder does not move torrents. Script paths refer to existing server files; the app neither uploads nor executes scripts. Default trackers use one URL per line and blank lines between tiers. Schedules follow the server's time zone and support overnight intervals. Speeds use decimal kB/s; cache uses MiB.

The per-add Start choice overrides the server's automatic-start default (a caption cross-references General ▸ "Show options when adding torrents"). **Delete .torrent files after they are added** (`trash-original-torrent-files`) makes the server delete a torrent's .torrent file once added, including files from its watch folder; it is distinct from this Mac's local .torrent removal setting, and the captions say so. The watch folder itself (`watch-dir`, `watch-dir-enabled`) is not in the 4.1 RPC spec's session parameters at all (neither readable via `session-get` nor settable via `session-set`), so the caption points to the server's settings.json instead. Modern transport preferences replace the deprecated µTP checkbox when available; the two setters are never sent together by the editor.

**Blocklist** (Advanced tab, collapsed) is for people who already have a list they trust, and always shows a warning that it is not privacy or legal protection: the server's address stays visible, and a VPN on the machine running Transmission is what hides it. **Update Blocklist** asks the server to download the list from its saved HTTP or HTTPS URL (apply edits first) and shows how many rules are loaded. Turning the blocklist off stops the server using the rules; RPC has no way to delete them.

## Editing and saving

- **One Apply and one Revert per server.** They cover the Connection tab, the presets and the server tabs together. General has no Apply: its controls apply immediately and never mark a server as edited.
- **Apply order.** The server-side changes go first: validate, check current values for conflicts, send a sparse `session-set`, verify the readback. Only after that succeeds are the Mac-side fields saved (which may reconnect and rebuild the Server menu). If the server write fails or needs a Revert, nothing is saved locally and every edit is kept. After an Apply, the toolbar speed pull-down and Server ▸ Speed Limits refresh.
- **Unsaved edits** show a dot on the server's row and in the window's close button. Switching tabs keeps edits. Selecting another row, adding a server, closing (⌘W) or quitting asks **Apply / Discard / Cancel**. Opening Settings from a menu while it's already open only changes the selection; it never discards edits.
- **Return** commits the focused field and never applies; **Esc** does nothing special. Apply and Revert have no key equivalents.
- **Revert** discards every unsaved edit to the server (Connection, presets and the server tabs) and loads the server's current values again. There is no separate Reload: Revert also clears the "changed on the server" notice and a failed, unverified write. Values load when a server is first selected and on Revert, never from the poll — except that the Speed fields follow limits changed from the speed menus when they have no unsaved edits. If they do, the status line says the limits changed on the server and offers Revert; the conflict check blocks a stale Apply meanwhile.
- **Plain-HTTP warning:** a line under Host names every host reached over plain HTTP except this Mac (loopback), since your Transmission username, password and traffic cross the network unencrypted, a LAN included. It updates as you type and clears when **Use HTTPS** is on (or the host has an `https://` scheme).
- **Test Connection** sits in the Connection form under the credentials. It probes every host exactly as typed (unsaved edits included, custom headers too) and reports each one ✓/✗, so it works for a new server or one whose server tabs are blocked. A server that answers with a redirect is reported as such: an HTTPS upgrade asks you to turn on Use HTTPS, and a redirect to another host (typically an access proxy's sign-in page) points at Custom Headers.
- **Access Proxy** (Connection tab, above Test Connection): a disclosure group, **closed by default**, holding Cloudflare Access and Custom Headers. Both are off for every server; the group opens by itself when either is on or a header needs fixing, and remembers being opened per server. Most servers never need it.
- **Cloudflare Access** (inside Access Proxy, above Custom Headers): check **Sign in with Cloudflare Access** to show its status and buttons, click **Apply**, then **Sign In…** to sign in through your browser (Cloudflare Managed OAuth; the Access application needs Managed OAuth on and its Binding Cookie off). The status shows when you signed in; the session renews itself until its grant ends, then the main window asks once to sign in again. **Sign Out** revokes it. Tokens are kept in the Keychain, not in the server's settings, so signing in or out never needs Apply. See [CLOUDFLARE_ACCESS.md](CLOUDFLARE_ACCESS.md).
- **Custom Headers** (inside Access Proxy, below Cloudflare Access): check **Send custom headers** to show the table and send them with every request to that server over HTTPS (or to this Mac), e.g. the service-token headers an access proxy requires. Names are saved with the server; values are kept in the Keychain and shown masked. A reserved name (Host, Authorization, Content-Type, …), a duplicate or a malformed name is shown in red with the reason and blocks Apply and Test Connection while sending is on; turned off, the headers are kept but neither sent nor checked. A plain-HTTP host (such as a LAN fallback) never receives them, since the values are secrets. Delete removes the selected rows. Changing a header reconnects.
- **Blocked states.** A new server shows "Apply the connection first" until it's saved. While connecting the tabs show a spinner; when unreachable, "Can't reach <server>" with **Retry** and **Test Connection** (which tests the Connection form as typed). The Mac-side presets stay editable throughout.
- **The server list.** Drag rows to reorder, **+** to add, **−** to remove (Edit ▸ Undo puts it back), and **Default** (Make this the default server) in the sidebar footer (also on the right-click menu; enabled for a saved server that isn't already the default). These apply immediately.
- An uncertain response, rejected value or failed readback requires **Revert** (which refetches) before another server-side save. RPC has no atomic compare-and-swap; edits by another client between preflight and write remain possible.
- Unknown future encryption/transport values remain unchanged until explicitly edited. Capabilities use returned fields and RPC version metadata, not the daemon's product version string.
- **Keyboard and VoiceOver.** ↑/↓ move through the sidebar and Ctrl-Tab / Ctrl-Shift-Tab through the tabs (⌘1–⌘0 still switch servers). Rows read e.g. "N5, server, connected, default, edited"; scope tags are accessibility help; Apply results are announced; a validation error opens the field's group and focuses it.
- The window is resizable (minimum 760×560) and remembers its frame (`SettingsWindow2`), selection, per-server tab and open groups.

## Groups and diagnostics

**Manage Groups…** (Speed tab) opens the bandwidth groups editor as a sheet over Settings: named groups, download/upload limits and whether they honor session limits. **Apply Group** is its own save boundary with conflict checks, sparse writes and verified readback; **Done** closes the sheet. Group creation is explicit; Transmission has no group rename/delete RPC. Assign or clear a group for selected torrents using **Torrent → Bandwidth Group…** or the torrent context menu.

Port tests check the server's currently applied incoming port, regardless of unsaved edits. Automatic tests retain compatibility with older servers; explicit IPv4/IPv6 requires RPC 6.0 / Transmission 4.1 or newer. Missing results and request errors are never reported as a closed port.

A closed incoming port means the daemon's external test could not reach it. It does not mean this app cannot connect, or prove VPN failure.

Settings without session setters—such as watch-directory setup, preallocation, umask, HTTP proxy and RPC listening/credentials—still require server-side configuration. Protocol coverage is based on the [4.1.4 implementation](https://github.com/transmission/transmission/blob/4.1.4/libtransmission/rpcimpl.cc) and [RPC specification](https://github.com/transmission/transmission/blob/4.1.4/docs/rpc-spec.md).

## Testing

```sh
# Standalone model, lifecycle, RPC and native AppKit suites through CLT:
bash scripts/test-server-options.sh

# Complete project suite with full Xcode and XcodeGen:
xcodegen generate
xcodebuild -project TransmissionRemote.xcodeproj -scheme TransmissionRemote \
  -configuration Debug test
```

`ServerSettingsScopeTests` cover the tier mapping (every field has one tab, tier and group; no dependent field is more hidden than its parent), availability, the apply plan and its order (a failed server write saves nothing locally and keeps every edit), poll-absorbed speed values, and per-server apply/revert in `SettingsEditor`. `ServerSettingsWindowTests` drive the embedded form against a stub service: controls, dependencies, Return/Esc, apply order with presets, blocked states and Retry, Revert refetching, the Make Default button, Test Connection placement, the custom headers table (add, validation, remove, Revert, selection color), remembered tabs, group expansion on validation errors, and light/dark layout at the minimum size. `ServerReorderDropTests` cover dragging rows in the sidebar.

Native arrow/Space navigation requires a foreground application. That check runs in the standalone helper and is explicitly skipped in the background-only Xcode test host.

To look at the window without driving the UI, launch the Debug binary with an isolated preferences file and `-OpenSettings general|connection|transfers|speed|network|advanced` (honored only together with `-PreferencesPath`).

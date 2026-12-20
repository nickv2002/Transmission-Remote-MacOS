---
permalink: /settings/
title: Settings
description: App preferences and the server's own settings, in one window.
---
# Settings

Open **Settings** with ⌘,. The sidebar has **General** for the app and one row per server. Each server shows five tabs: **Connection**, **Transfers**, **Speed**, **Network** and **Advanced**. Connection is covered under [Servers]({{ site.baseurl }}/servers/); the rest is below.

{% include shot.html src="settings-general" w=860 h=672 eager=true alt="Settings, General pane" caption="General settings apply the moment you change them." %}

## General

These apply immediately and are stored on this Mac:

- the refresh interval, and whether to check for updates automatically;
- **Notify when downloads finish**, off by default. Ticking it is the only thing that asks macOS for notification permission. A finished download posts one notification, and more than three at once become a single summary. Clicking it brings the window forward with those torrents selected;
- how the Files tab lists folders, and whether the Info tab shows the piece map;
- what happens to a `.torrent` file after adding it, whether to show options when adding, and clipboard pickup of magnet links (off by default);
- making Transmission Remote the default app for magnet links and `.torrent` files;
- **Advanced**: peer countries and speed smoothing, both off by default;
- the title bar and toolbar labels, also in the **View** menu.

## Server tabs

{% include shot.html src="settings-speed" w=860 h=672 alt="A server's Speed tab with limits and turtle mode" caption="Speed limits, turtle mode and the menu presets." %}

Open the active server's tabs with the **Server Settings** toolbar button or **Server ▸ Server Settings…** (⌥⌘,); both reopen the tab you used last. **Server ▸ Manage Servers…** opens Connection and **Edit Presets…** in the speed menus opens Speed. Any server can be edited, not only the active one.

Every group is tagged **Stored on the server** (shared by every client of that server) or **Stored on this Mac**. Essentials sit at the top of each tab, and less-used groups start collapsed and remember whether you opened them. Against Transmission 4.1, 52 session settings are editable; older servers keep the controls they support and the rest are disabled.

| Tab | Stored | Controls |
| --- | --- | --- |
| Connection | this Mac | Name, hosts, port, HTTPS, RPC path, credentials, path mappings, [access proxy]({{ site.baseurl }}/servers/#behind-an-access-proxy). See [Servers]({{ site.baseurl }}/servers/) |
| Transfers | server | Default folder and automatic start; seeding ratio and idle limits; download/seeding queues. Collapsed: incomplete-files folder, `.part` naming, sequential download, stalled torrents |
| Speed | server + this Mac | Regular and turtle-mode limits; **Menu presets** (this Mac). Collapsed: schedule, bandwidth groups |
| Network | server | Peer port, random port, port forwarding, **Test Incoming Port**. Collapsed: encryption, peer limits |
| Advanced | server | Peer discovery (PEX, DHT, LPD, µTP), deleting added .torrent files, cache and request queue, RPC brute-force protection. Collapsed: default trackers, server scripts, blocklist |

### Apply and Revert

- Each server has **one Apply and one Revert**, covering the Connection tab, the presets and the server tabs together. General has no Apply.
- Apply sends the server changes first, checks them by reading them back, and only then saves the Mac-side part. If the server write fails, nothing is saved locally and every edit is kept.
- If someone changes the same setting on the server in the meantime, the app notices instead of overwriting it. After an uncertain or rejected write, **Revert** before trying again.
- **Revert** discards your edits and reads the values again from the server. Values load when a server is first shown and on Revert, not from the regular refresh; the Speed fields do follow limits changed from the speed menus while you have no edits there.
- Unsaved edits show a dot on the server's row. Switching tabs keeps them. Changing server, adding one, closing the window or quitting asks Apply / Discard / Cancel. Return commits a field but never applies.
- The server list applies immediately: drag to reorder, **+** to add, **−** to remove (Edit ▸ Undo brings it back), **Default** to choose the server that opens first.
- If a server can't be reached, its tabs show **Retry** and **Test Connection**; the menu presets stay editable.

### Notes on specific settings

- Paths refer to the server's filesystem. Changing the download folder does not move torrents. Script paths must be existing server files; the app neither uploads nor runs scripts.
- Speeds are decimal kB/s and the cache is in MiB. Schedules follow the server's time zone and can run overnight. Default trackers take one URL per line, with a blank line between tiers.
- **Delete .torrent files after they are added** makes the server delete a torrent's .torrent file once added, including files from its watch folder. It is separate from this Mac's own .torrent setting.
- **Test Incoming Port** checks the port the server is using now, ignoring unsaved edits. A closed result means the server's external test couldn't reach it; it doesn't mean this app can't connect, and it doesn't prove a VPN failure.
- **Manage Groups…** (Speed tab) edits bandwidth groups in a sheet with its own **Apply Group**. Groups can't be renamed or deleted, because Transmission has no way to do that remotely. Assign one with **Torrent ▸ Bandwidth Group…**.
- **Blocklist** is for people who already have a list they trust. It is not privacy protection: your address stays visible, and a VPN on the machine running Transmission is what hides it. **Update Blocklist** asks the server to fetch the list (apply edits first). Turning it off stops the server using the rules; they can't be deleted remotely.
- Some settings can't be changed remotely at all and need Transmission's own `settings.json`: watch folder, preallocation, umask, HTTP proxy and RPC listening/credentials.

## Server ▸ Statistics

⌘Y opens a read-only window with the server's totals for this run and for all time. It follows the active server and only fetches while it is on screen.

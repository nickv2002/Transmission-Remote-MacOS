---
permalink: /settings/
title: Settings
description: App preferences and the server's own settings, in one window.
---
# Settings

Open **Settings** with ⌘,. The sidebar has **General** for the app and one row per server. Each server shows five tabs: **Connection**, **Transfers**, **Speed**, **Network** and **Advanced**.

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

## Server settings

{% include shot.html src="settings-speed" w=860 h=672 alt="A server's Speed tab with limits and turtle mode" caption="Speed limits, turtle mode and the menu presets." %}

Everything except Connection is Transmission's own configuration, read from and written to the server. The full list of controls is in the [server settings reference]({{ site.baseurl }}/SERVER_SETTINGS.html). Some points worth knowing:

- Each server has **one Apply and one Revert**. Apply sends the changes to the server first, checks them by reading them back, and only then saves the local part.
- If someone changes the same setting on the server in the meantime, the app notices instead of overwriting it.
- Switching tabs keeps your edits. Changing server, adding one, closing the window or quitting asks whether to apply, discard or cancel.
- **Revert** discards your edits and reads the values again from the server.
- Less-used groups start collapsed, so the essentials stay in view.
- Menu presets for the toolbar's **Speed Limits** pull-down are edited on the Speed tab.

## Server ▸ Statistics

⌘Y opens a read-only window with the server's totals for this run and for all time. It follows the active server and only fetches while it is on screen.

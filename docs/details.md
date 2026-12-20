---
permalink: /details/
title: Details pane
description: The Info, Files, Trackers, Peers and Properties tabs under the torrent list.
---
# Details pane

Select exactly one torrent and the pane under the list shows it. Each tab fetches its data only while it is on screen, so an idle window costs the daemon almost nothing.

## Info

{% include shot.html src="info" w=1030 h=760 alt="The Info tab: a piece map and transfer details for a Kali Linux installer" caption="The piece map shows which pieces you have, above a grid of the torrent's details." %}

A piece map and speed graph, then name, location, status, progress, ratio, size, downloaded and uploaded totals, rates, ETA, peers, tracker, labels and dates. The piece map can be turned off in **Settings ▸ General**.

## Files

{% include shot.html src="files" w=1030 h=760 alt="The Files tab showing a torrent's files with checkboxes and priorities" caption="Tick files to download and set priorities. Folder actions apply to everything beneath." %}

A tree of the torrent's files with tri-state checkboxes (wanted or not) and a priority per file. Actions on a folder apply to every file beneath it. Folders can be listed before files. Right-click a file to **Reveal in Finder** or **Open** when a [path mapping]({{ site.baseurl }}/servers/#reveal-in-finder) matches.

## Trackers

{% include shot.html src="trackers" w=1030 h=760 alt="The Trackers tab" caption="Trackers are read-only here. Edit them in Properties." %}

Every tracker with its status, seeds, peers and last announce.

## Peers

{% include shot.html src="peers" w=1030 h=760 alt="The Peers tab listing connected peers with addresses, clients, flags and speeds" caption="Hover the Flags column for a plain-language legend." %}

Address, client, flags, progress and both speeds. Hover the flag letters for what each one means. An optional **Country** column shows a flag for each peer. It is off by default: turning it on in **Settings ▸ General ▸ Advanced** downloads a free 4.6 MB country database (DB-IP "IP to Country Lite", CC BY 4.0), and turning it off deletes the file again. Nothing is bundled or fetched otherwise.

## Properties

{% include shot.html src="properties" w=1030 h=760 alt="The Properties tab with speed limits, seeding, peers and trackers sections" caption="Edit one torrent or a whole selection. Apply sends only what changed." %}

Press ⌘I, or choose **Torrent ▸ Properties…**, to edit the table selection:

- **Speed**: per-torrent download and upload limits, and whether the daemon's global limits apply;
- **Seeding**: ratio and idle-time limits, with "Server default" shown for what you would inherit;
- **Peers**: the connection limit;
- **Trackers**: the tracker list, editable for one torrent at a time. Duplicate URLs are rejected.

With several torrents selected, values that differ show as *Mixed*, and only the fields you change are sent. **Revert** drops your edits. If you change the selection with unsaved edits, the app asks whether to apply, discard or keep editing.

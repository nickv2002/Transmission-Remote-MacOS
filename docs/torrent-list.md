---
permalink: /torrent-list/
title: The torrent list
description: Columns, sidebar filters, search and the actions available on torrents.
---
# The torrent list

{% include shot.html src="main" w=1030 h=760 eager=true alt="The main window with the Linux distribution torrents list, the sidebar and the Info tab" caption="The main window, showing a handful of Linux distribution torrents." %}

## Columns

The list shows Name, a state-coloured **Progress** bar and the queue position by default. Right-click the header, or use **View**, to show more: Size, Uploaded, Ratio Limit, Added, **Added (Relative)** ("5 minutes ago", with the exact time in the tooltip), Tracker, Error, Seeds, Peers, Priority and Labels. Drag columns to reorder them and click a header to sort. Column choices, sort order and the window layout are remembered.

## Status icons and progress

Each name has an icon for its state: downloading, seeding, checking, queued, stopped, finished or error, in the same symbols and colours as the sidebar's Status filters. Hover it for the state or the error message. **View ▸ Show Status Icons** turns them all off, errors included; it is on by default.

The **Progress** bar is coloured while something is happening: blue for downloading, orange for checking, green for seeding and red for an error. Queued, stopped and finished torrents are grey. **View ▸ Show Seed Ratio Progress** (off by default) adds a second level to a seeding torrent's bar, showing how far it is toward its seed ratio limit, when it has one.

## Sidebar filters

The sidebar groups torrents by **Status** (All, Downloading, Completed, Active, Inactive, Stopped, Error, Waiting), **Trackers**, **Folders** and **Labels**. Each row has a live count, which reflects what is selected in the other groups. Drag the groups to reorder them. The Labels group starts collapsed.

Click a row to filter by it. You can select more than one:

- **⌘-click** adds or removes a row, and **⇧-click** selects a range.
- Rows in the same group match any of them, and different groups must all match. **Active** and **Stopped** together show both; **Active** plus a tracker shows that tracker's active torrents.
- **All** can't be combined with other rows. Clicking it clears every filter.
- Right-click a tracker, folder or label and choose **Invert Selection**. On an unselected row, it selects everything in that group except that one. On a selected row, it selects the rows in the group that aren't selected.

Collapsing a group keeps its filter until you click another row without ⌘ or ⇧.

The toolbar search field filters by name, either fuzzy or exact. The status bar shows the connection and server version under the sidebar, and the counts per status, the current transfer rates, free space on the server and a small rate graph under the list.

## Actions

Select one or more torrents, then use the toolbar, the **Torrent** menu or the right-click menu:

- **Start**, **Stop** and **Force Start**;
- **Rename** and **Move** (the server moves the data), **Verify**;
- move up or down the queue, and set the **bandwidth priority**. The current priority has a check mark, and several marks when the selection is mixed;
- **Remove…**, with or without deleting the data;
- **Reveal in Finder** and **Open**, when the torrent's folder maps to one on your Mac. See [Servers]({{ site.baseurl }}/servers/#reveal-in-finder).

## Labels

Torrents can carry labels, which the server stores (Transmission 3.00 and later). Add or remove them from the right-click menu. The app only asks the server for labels while something shows them: the Labels column, the open Labels section of the sidebar, or the Info tab. Typing a label offers the ones already in use.

## Speed

The **Speed Limits** pull-down in the toolbar changes the server's global limits and turtle mode directly. The presets in it are yours, kept per server. Optionally, **Settings ▸ General ▸ Smooth transfer speeds** shows each torrent's speed averaged over its last three refreshes.

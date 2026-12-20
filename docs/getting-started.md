---
permalink: /getting-started/
title: Get started
description: Install Transmission Remote, connect it to your daemon and add a first torrent.
---
# Get started

## Install

Download the latest build from the [Releases page]({{ site.repo }}/releases/latest), unzip it and drag **Transmission Remote** to Applications. It is signed with a Developer ID certificate and notarized by Apple, so it opens without Gatekeeper workarounds.

With [Homebrew](https://brew.sh):

```sh
brew tap nickv2002/tap
brew trust --cask nickv2002/tap/transmission-remote
brew install --cask transmission-remote
```

The app updates itself through Sparkle, so `brew upgrade` leaves it alone.

## Connect to your daemon

On first launch the app opens **Settings ▸ Connection** for you. Fill in:

- **Host**: an address such as `192.168.1.20` or `nas.local`. You can list several, separated by commas, and the app uses the first one that answers. See [Servers]({{ site.baseurl }}/servers/).
- **Port** (Transmission's default is 9091), **Use HTTPS** if the daemon speaks it, and the **RPC path** (default `/transmission/rpc`).
- **Username** and **password**, if the daemon asks for them.

Press **Test Connection** to check every address at once, then **Apply**.

The app works with Transmission 3.00 and later. Against 4.1 and newer it speaks the JSON-RPC 2.0 protocol, and it falls back to the older protocol when a daemon only knows that one.

## Add a torrent

Use any of these:

- the **+** button in the toolbar, or **File ▸ Open…** (⌘O) for a `.torrent` file and **Open Location…** (⌘L) for a magnet link or URL;
- drag a `.torrent` file or a link onto the window;
- Finder's **Open With**, or clicking a `magnet:` link in a browser. The app can make itself the default for both in **Settings ▸ General**.

By default an options sheet lets you pick the folder and whether to start right away. Turn **Show options when adding torrents** off to add straight to the default folder. A torrent you already have is flagged as a duplicate.

## Where to next

- [The torrent list]({{ site.baseurl }}/torrent-list/): columns, filters, search and actions.
- [The details pane]({{ site.baseurl }}/details/): files, trackers, peers and per-torrent properties.
- [Settings]({{ site.baseurl }}/settings/): speed limits, notifications, peer countries.

---
title: What I chose not to build
---

# Feature decisions

What I chose not to build (yet), and why. This app is deliberately small: a native Mac client for daily use against a Transmission server, not a feature-for-feature copy of the old Transmission Remote GUI. A "no" here usually means "not without a concrete use case", not "never": open an issue with yours.

Contributed work I ported is credited in the commit (`Co-authored-by`) and listed in the [changelog](https://github.com/nickv2002/Transmission-Remote-MacOS/blob/main/CHANGELOG.md).

## Not planned

| Feature | Decision | Why |
|---|---|---|
| Start/Stop All Torrents ([#46](https://github.com/nickv2002/Transmission-Remote-MacOS/pull/46)) | Skipped | ⌘A, then Start or Stop, does the same, and it respects the current filter and search. |
| Peer hostnames (reverse DNS in the Peers tab, [#48](https://github.com/nickv2002/Transmission-Remote-MacOS/pull/48)) | Skipped for now | Looking up hostnames sends every peer address you view to your DNS resolver, which is a privacy cost, and the Peers tab can already show each peer's country (opt-in, Settings ▸ General ▸ Advanced). I've asked for a use case that would justify it. |
| Tracker editing from the Trackers tab ([#45](https://github.com/nickv2002/Transmission-Remote-MacOS/pull/45)) | Skipped | The Properties tab (⌘I) already edits a torrent's tracker list, with tiers and validation. A second editor would mean two places to keep correct. |
| Download folder rules ([#42](https://github.com/nickv2002/Transmission-Remote-MacOS/pull/42)) | Won't do | Routing by file names is a personal set of rules, and a small script does it with your own logic and no new parser in the app. See [docs/FOLDER_ROUTING.md](FOLDER_ROUTING.md). |
| Watch folder ([#43](https://github.com/nickv2002/Transmission-Remote-MacOS/pull/43)) | Won't do | A folder watcher plus a small script does the job and lets you route torrents by your own rules. See [docs/FOLDER_ROUTING.md](FOLDER_ROUTING.md) and the [examples](../examples/folder-routing/). |
| Transmission 4.1.0 betas 1–3 ([#51](https://github.com/nickv2002/Transmission-Remote-MacOS/pull/51)) | Skipped | Those betas report rpc-version 18 but predate JSON-RPC 2.0, which arrived in beta 4. They answer the probe with a reply only they send, so supporting them means a fallback for builds that are over a year old and were replaced by 4.1.0 (2026-01-27). Update Transmission to 4.1.0 or later, or use app version 2026.11.29.1, the last without the JSON-RPC probe, until then; Test Connection says so. |
| Full-height sidebar ([#58](https://github.com/nickv2002/Transmission-Remote-MacOS/pull/58)) | Skipped | The toolbar starts to the right of a full-height sidebar, so at ordinary window widths the Server, Speed Limits and Server Settings items drop into the overflow menu. I took its status bar change (see below). |
| Title bar hidden by default ([#58](https://github.com/nickv2002/Transmission-Remote-MacOS/pull/58)) | Skipped | The title bar stays shown on new installs, which leaves the toolbar more room. View ▸ Show Title Bar already hides it. |

## Deferred

| Feature | Status | Why |
|---|---|---|
| Menu bar mode and hiding the Dock icon ([#48](https://github.com/nickv2002/Transmission-Remote-MacOS/pull/48)) | Deferred | It changes how the app lives when its window is closed (quitting, reopening, the unsaved-edits prompt), which is more to build and test than I want to take on now. |
| Choosing files before adding a torrent ([#42](https://github.com/nickv2002/Transmission-Remote-MacOS/pull/42)) | Deferred | It needs the torrent's file list before it's added. That means either parsing untrusted `.torrent` files on the Mac (about 350 lines of new parser code to maintain) or adding the torrent paused and reading the list from the server. That choice comes first. |

## Ported, with changes

| Feature | What I changed |
|---|---|
| Download-finished notifications ([#48](https://github.com/nickv2002/Transmission-Remote-MacOS/pull/48)) | Each notification names the torrent instead of giving only a count; more than three at once become one summary listing the names. Off by default; ticking it is the only thing that asks macOS for permission. |
| Speed smoothing ([#48](https://github.com/nickv2002/Transmission-Remote-MacOS/pull/48)) | A setting, off by default, so the speeds shown are the server's own unless you turn it on. |
| Sparkle updates ([#48](https://github.com/nickv2002/Transmission-Remote-MacOS/pull/48)) | Off in Debug builds only, so a local build is never replaced by a release. Release builds update as before. |
| Peers tab targeting ([#48](https://github.com/nickv2002/Transmission-Remote-MacOS/pull/48)) | Taken without the hostname lookups. Peers are fetched by torrent hash, and the detail tabs stop fetching while the app is hidden or the window is closed or minimized. |
| Profile import/export ([#44](https://github.com/nickv2002/Transmission-Remote-MacOS/pull/44)) | Without folder rules (won't do, see above). Imported path mappings are shown in the preview before anything is saved. |
| Blocklist settings and Update Blocklist ([#46](https://github.com/nickv2002/Transmission-Remote-MacOS/pull/46)) | Offered for people who have a list they trust, but out of the way (Advanced tab, collapsed) and always with a warning: a blocklist is not privacy or legal protection, and a VPN on the machine running Transmission is the way to hide its address. |
| Labels ([#45](https://github.com/nickv2002/Transmission-Remote-MacOS/pull/45)) | Rebuilt much smaller, with no setting. Labels cost nothing until something shows them: the app asks the server for them only while the Labels column is shown, the sidebar's Labels section (collapsed by default) is open or filtering, or the Info tab is up. Add Label… / Remove Label… read the labels fresh from the server before writing (Transmission 3.00 and later, RPC 16). Plain strings, one `torrent-set` per distinct result, no verification layer. |
| Status icons ([#58](https://github.com/nickv2002/Transmission-Remote-MacOS/pull/58)) | They use the symbols and colors of the sidebar's Status filters. View ▸ Show Status Icons turns them all off, the error triangle included; on by default. |
| Progress bar ([#58](https://github.com/nickv2002/Transmission-Remote-MacOS/pull/58)) | The bar and its colors as contributed. The seed ratio level inside it is View ▸ Show Seed Ratio Progress, off by default, so the ratio fields are only fetched when you ask for them. |
| Connection status under the sidebar ([#58](https://github.com/nickv2002/Transmission-Remote-MacOS/pull/58)) | Only the status bar is split at the sidebar divider; the sidebar is unchanged. The version is shown without its build hash (still in the tooltip), and a connection error uses the wider section. |
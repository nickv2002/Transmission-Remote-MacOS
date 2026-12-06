# Feature decisions

What I chose not to build (yet), and why. This app is deliberately small: a native Mac client for daily use against a Transmission daemon, not a feature-for-feature copy of the old Transmission Remote GUI. A "no" here usually means "not without a concrete use case", not "never": open an issue with yours.

Contributed work I ported is credited in the commit (`Co-authored-by`) and listed in the [changelog](../CHANGELOG.md).

## Not planned

| Feature | Decision | Why |
|---|---|---|
| Start/Stop All Torrents ([#46](https://github.com/nickv2002/Transmission-Remote-MacOS/pull/46)) | Skipped | ⌘A, then Start or Stop, does the same, and it respects the current filter and search. |
| Peer hostnames (reverse DNS in the Peers tab, [#48](https://github.com/nickv2002/Transmission-Remote-MacOS/pull/48)) | Skipped for now | Looking up hostnames sends every peer address you view to your DNS resolver, which is a privacy cost, and the Peers tab can already show each peer's country (opt-in, Settings ▸ General ▸ Advanced). I've asked for a use case that would justify it. |
| Blocklist settings and Update Blocklist ([#46](https://github.com/nickv2002/Transmission-Remote-MacOS/pull/46)) | Skipped for now | Public blocklists don't do much against their usual target: the firms that monitor swarms for copyrighted material use many changing addresses that the lists don't keep up with. I've asked how it's used in practice; a concrete case, such as a private list you maintain, would change this. A blocklist set up on the daemon itself (its `settings.json` or web interface) keeps working. |
| Label filtering, the Labels column and sidebar group | Dropped in the rewrite | Not needed for the daily use this app is built around. Transmission stores labels itself (RPC version 16, Transmission 3.00 and later), so they can come back without changing the daemon; [#45](https://github.com/nickv2002/Transmission-Remote-MacOS/pull/45)'s label UI is parked, not rejected. |
| Tracker editing from the Trackers tab ([#45](https://github.com/nickv2002/Transmission-Remote-MacOS/pull/45)) | Skipped | The Properties tab (⌘I) already edits a torrent's tracker list, with tiers and validation. A second editor would mean two places to keep correct. |
| Watch folder ([#43](https://github.com/nickv2002/Transmission-Remote-MacOS/pull/43)) | Not built in | A folder watcher plus a small script does the job and lets you route torrents by your own rules. See [docs/FOLDER_ROUTING.md](FOLDER_ROUTING.md) and the [examples](../examples/folder-routing/). |
| Transmission 4.1.0 betas 1–3 ([#51](https://github.com/nickv2002/Transmission-Remote-MacOS/pull/51)) | Skipped | Those betas report rpc-version 18 but predate JSON-RPC 2.0, which arrived in beta 4. They answer the probe with a reply only they send, so supporting them means a fallback for builds that are over a year old and were replaced by 4.1.0 (2026-01-27). Update the daemon to 4.1.0 or later, or use app version 2026.11.29.1, the last without the JSON-RPC probe, until then; Test Connection says so. |

## Deferred

| Feature | Status | Why |
|---|---|---|
| Menu bar mode and hiding the Dock icon ([#48](https://github.com/nickv2002/Transmission-Remote-MacOS/pull/48)) | Deferred | It changes how the app lives when its window is closed (quitting, reopening, the unsaved-edits prompt), which is more to build and test than I want to take on now. |
| Choosing files before adding a torrent, and folder rules ([#42](https://github.com/nickv2002/Transmission-Remote-MacOS/pull/42)) | Deferred | Both need the torrent's file list before it's added. That means either parsing untrusted `.torrent` files on the Mac (about 350 lines of new parser code to maintain) or adding the torrent paused and reading the list from the daemon. That choice comes first. |

## Ported, with changes

| Feature | What I changed |
|---|---|
| Download-finished notifications ([#48](https://github.com/nickv2002/Transmission-Remote-MacOS/pull/48)) | Each notification names the torrent instead of giving only a count; more than three at once become one summary listing the names. Off by default; ticking it is the only thing that asks macOS for permission. |
| Speed smoothing ([#48](https://github.com/nickv2002/Transmission-Remote-MacOS/pull/48)) | A setting, off by default, so the speeds shown are the daemon's own unless you turn it on. |
| Sparkle updates ([#48](https://github.com/nickv2002/Transmission-Remote-MacOS/pull/48)) | Off in Debug builds only, so a local build is never replaced by a release. Release builds update as before. |
| Peers tab targeting ([#48](https://github.com/nickv2002/Transmission-Remote-MacOS/pull/48)) | Taken without the hostname lookups. Peers are fetched by torrent hash, and the detail tabs stop fetching while the app is hidden or the window is closed or minimized. |
| Profile import/export ([#44](https://github.com/nickv2002/Transmission-Remote-MacOS/pull/44)) | Without folder rules (see #42 above). Imported path mappings are shown in the preview before anything is saved. |

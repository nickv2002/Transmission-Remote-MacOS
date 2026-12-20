---
permalink: /automation/
title: Automation
description: AppleScript, magnet links, and filing downloaded .torrent files into folders.
---
# Automation

## AppleScript

The app has a scripting dictionary. Open it with **File ▸ Open Dictionary…** in Script Editor and choose Transmission Remote. For example:

```applescript
tell application "Transmission Remote"
  connection state
  name of every torrent
  set search text to "debian"
end tell
```

Torrents expose their name, status, progress, rates, ETA, size, folder, priority and error, and the app has commands such as `start`, `stop`, `force start`, `verify` and `reannounce`. The `selection` property can be set to a list of torrents.

## Magnet links and `.torrent` files

The app registers for `magnet:` links and `.torrent` files. Make it the default for both in **Settings ▸ General**. A link that arrives while the app is still connecting waits until it is ready, then shows the add sheet. The same torrent arriving twice within ten seconds is added once.

## Filing downloads into folders

Folder rules aren't built in, on purpose. There is a recipe instead: a Shortcuts automation that watches your Downloads folder and runs a small script, which adds each new `.torrent` to the download folder your rules choose. See [Folder routing recipe]({{ site.baseurl }}/FOLDER_ROUTING.html), and [what I chose not to build]({{ site.baseurl }}/DECISIONS.html) for why.

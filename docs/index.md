---
title: Transmission Remote for macOS
---
<section class="hero">
  <img class="icon" src="{{ site.baseurl }}/assets/icon.png" alt="Transmission Remote app icon" width="128" height="128">
  <h1>Your Transmission server,<br>as a Mac app.</h1>
  <p class="tag">A small, fast, fully native Mac client for a Transmission BitTorrent server. Built in Swift and AppKit,
    signed and notarized by Apple, with no cross-platform runtime.</p>
  <div class="cta">
    <a class="button" href="{{ site.repo }}/releases/latest">Download for Mac</a>
    <a class="button secondary" href="#install">Homebrew</a>
  </div>
  <p class="req"><a href="{{ site.baseurl }}/DECISIONS.html">Deliberately small</a> · Free and open source (GPLv2) · Works with Transmission 3.00 and later · Updates itself with Sparkle</p>
</section>

<div class="shot">
  <picture><source media="(prefers-color-scheme: dark)" srcset="{{ site.baseurl }}/assets/shots/main-dark.png"><img src="{{ site.baseurl }}/assets/shots/main.png" alt="The main window listing Linux distribution torrents with progress bars, a sidebar of filters and the Info tab open" width="1030" height="760" fetchpriority="high"></picture>
</div>

<section class="section" id="features">
  <h2>Everything you do every day. Nothing you don't.</h2>
  <p class="sub">The window, the filters and the menus behave like the rest of macOS.</p>
  <div class="grid">
    <div class="card"><h3>A live list</h3><p>State-coloured progress bars, sortable, hideable and reorderable columns, fuzzy search, and a status bar with counts, free space and a speed graph.
      <a href="{{ site.baseurl }}/torrent-list/">The torrent list</a></p></div>
    <div class="card"><h3>Filter the way you think</h3><p>The sidebar groups torrents by status, tracker, download folder and label, with live counts. ⌘-click to combine filters. Reorder or collapse the groups.</p></div>
    <div class="card"><h3>A detail pane</h3><p>Info with a piece map and speed graph, a Files tree with priorities, Trackers, Peers, and editable Properties.
      <a href="{{ site.baseurl }}/details/">The details pane</a></p></div>
    <div class="card"><h3>Many servers, many addresses</h3><p>Switch servers with ⌘1 to ⌘0. Give one server several addresses, for example a LAN IP and Tailscale, and it uses the first that answers.
      <a href="{{ site.baseurl }}/servers/">Servers</a></p></div>
    <div class="card"><h3>Behind an access proxy?</h3><p>Sign in with Cloudflare Access in your browser, or send custom headers whose values live in the Keychain.
      <a href="{{ site.baseurl }}/CLOUDFLARE_ACCESS.html">Cloudflare Access</a></p></div>
    <div class="card"><h3>Add torrents anywhere</h3><p>Drag and drop, ⌘O, ⌘L, Open With, <code>magnet:</code> links, or an optional clipboard pickup. Duplicates are caught.</p></div>
    <div class="card"><h3>Reveal in Finder</h3><p>Map a remote folder to a local one and open downloads straight from the list when the volume is mounted on your Mac.</p></div>
    <div class="card"><h3>Scriptable</h3><p>A real AppleScript dictionary, plus a Shortcuts recipe that files <code>.torrent</code> downloads into folders by your rules.
      <a href="{{ site.baseurl }}/automation/">Automation</a></p></div>
  </div>
</section>

<section class="section" id="settings">
  <h2>Every server setting, in one window</h2>
  <p class="sub">The Settings window edits both this Mac's preferences and the server's own session settings, with one Apply and Revert per server and no config files.</p>
  <div class="gallery">
    {% include shot.html src="settings-general" w=860 h=672 alt="Settings, General pane: refresh interval, notifications, incoming torrents and advanced options" caption="App settings apply immediately." %}
    {% include shot.html src="settings-speed" w=860 h=672 alt="Settings, a server's Speed tab with limits and turtle mode" caption="Speed limits and turtle mode, kept on the server." %}
  </div>
  <p class="sub" style="margin-top:16px"><a href="{{ site.baseurl }}/settings/">More about settings</a></p>
</section>

<section class="section" id="install">
  <h2>Install</h2>
  <p class="sub">Download the signed, notarized build from the <a href="{{ site.repo }}/releases/latest">Releases page</a>, unzip it and drag it to Applications.
    Or use Homebrew:</p>
  <div class="install">
    <div class="card"><h3>Homebrew</h3>
<pre><code>brew tap nickv2002/tap
brew trust --cask nickv2002/tap/transmission-remote
brew install --cask transmission-remote</code></pre>
      <p>The app updates itself, so <code>brew upgrade</code> leaves it alone.</p></div>
    <div class="card"><h3>Why another client?</h3><p>This is a from-scratch rewrite of the cross-platform
      <a href="https://github.com/transmission-remote-gui/transgui">Transmission Remote GUI</a> as a native Mac app.
      The old Pascal code lives on the <a href="{{ site.repo }}/tree/legacy-pascal"><code>legacy-pascal</code></a> branch.</p></div>
  </div>
</section>

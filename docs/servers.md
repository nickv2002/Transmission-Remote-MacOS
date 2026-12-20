---
permalink: /servers/
title: Servers
description: Several servers, several addresses per server, path mappings, and daemons behind an access proxy.
---
# Servers

## Several servers

Save as many servers as you like in **Settings**, and switch between them from the **Server** menu or the toolbar pull-down, or with ⌘1 to ⌘0. Drag servers to reorder them, and **Make Default** picks the one used at launch. Each server has its own presets and path mappings.

## Several addresses for one server

Put more than one address in a server's **Host** field, separated by commas or new lines:

```
10.0.1.2, nas.local, https://transmission.example.ts.net
```

Each entry can be a bare host, `host:port`, or a full `scheme://host[:port][/path]`. Anything you leave out is taken from the rest of the server's settings. On connecting, and after any failed refresh, the app tries them in order and uses the first that answers. That makes one saved server work at home and away, for example over a LAN address and over Tailscale.

**Test Connection** tries all of the addresses at once and reports a ✓ or ✗ for each.

## Reveal in Finder

A torrent's download folder is a path on the daemon. If the same volume is mounted on your Mac, add **path mappings** in the server's Connection tab, one `remote=local` pair per line:

```
/downloads=/Volumes/Media/downloads
```

The longest matching prefix wins. Right-click a torrent, or a file in the Files tab, and **Reveal in Finder** and **Open** are enabled when a mapping matches.

## Behind an access proxy

For a daemon published through a proxy, the Connection tab has an **Access Proxy** section:

- **Cloudflare Access**: sign in with your browser, with any login method your Access application offers. The session renews itself. Setup is in [Cloudflare Access]({{ site.baseurl }}/CLOUDFLARE_ACCESS.html).
- **Custom headers**: extra HTTP headers sent with every request, such as service-token headers. The values are kept in your login Keychain, not in the preferences file, and are only sent over HTTPS (or to localhost).

The app refuses to follow redirects from the daemon, so a login page standing in for the RPC endpoint produces a clear message instead of a mystery failure.

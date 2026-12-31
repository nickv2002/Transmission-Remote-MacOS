import AppKit

perfLog("main")
// Before AppKit starts, so the connection and the first torrent list overlap with
// building the UI. A load error is reported once the app can show an alert.
let preferences = Result { try PreferencesStore.loadReportingFirstRun() }
let refresh = (try? preferences.get()).map { RefreshController(config: $0.config, listCache: .standard) }
refresh?.connectEarly()

// Explicit AppKit entry point. (Relying on `@main` on a bare NSApplicationDelegate
// did not reliably install the delegate / start the run loop on this toolchain.)
let app = NSApplication.shared
let delegate = AppDelegate(preferences: preferences, refresh: refresh)
app.delegate = delegate
app.run()

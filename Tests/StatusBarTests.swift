import AppKit
import Testing

@Suite("Status bar", .serialized)
@MainActor
struct StatusBarTests {
    @Test func connectionSitsApartFromTheListTotals() {
        let controller = MainWindowController(config: .default)
        defer { controller.window?.close() }

        controller.updateStatusBar(state: .connected(version: "4.1.3 (abc123)"))
        #expect(controller.connectionLabel.stringValue == "Transmission 4.1.3")
        #expect(controller.connectionLabel.toolTip?.contains("(abc123)") == true)
        #expect(!controller.statusLabel.stringValue.contains("4.1.3"))

        controller.updateStatusBar(state: .failed("Connection timed out"))
        #expect(controller.connectionLabel.stringValue.isEmpty)
        #expect(controller.statusLabel.stringValue.hasPrefix("⚠︎ Connection timed out"))
    }
}

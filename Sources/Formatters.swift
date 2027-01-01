import Foundation

/// Shared display formatters for sizes, speeds, ETA, and ratios.
enum Formatters {
    /// UTF-16 length of the part of a file name a rename sheet selects first:
    /// everything before the final dot, so typing keeps the extension. A name
    /// with no extension (including ".bashrc" and a trailing dot) is selected whole.
    static func renameSelectionLength(_ name: String) -> Int {
        let full = name as NSString
        let ext = full.pathExtension as NSString
        return ext.length > 0 ? full.length - ext.length - 1 : full.length
    }

    private static func byteFormatter() -> ByteCountFormatter {
        let f = ByteCountFormatter()
        f.countStyle = .binary
        f.allowsNonnumericFormatting = false
        return f
    }

    static func size(_ bytes: Int64) -> String {
        byteFormatter().string(fromByteCount: max(0, bytes))
    }

    /// A transfer rate; blank when zero so idle rows stay quiet.
    static func speed(_ bytesPerSec: Int64) -> String {
        guard bytesPerSec > 0 else { return "" }
        let size = byteFormatter().string(fromByteCount: bytesPerSec)
        return String(localized: "\(size)/s")
    }

    /// Rounds down, so an unfinished torrent never reads "100%".
    static func percent(_ fraction: Double, precise: Bool = false) -> String {
        let clamped = min(max(fraction, 0), 1)
        let scale: Double = precise ? 10 : 1
        let full = 100 * scale
        // The nudge keeps float error from dropping a step (0.29 * 100 is 28.999…).
        var steps = (clamped * full + 1e-9).rounded(.down)
        if clamped < 1 { steps = min(steps, full - 1) }
        return String(format: precise ? "%.1f%%" : "%.0f%%", steps / scale)
    }

    static func ratio(_ value: Double) -> String {
        guard value >= 0 else { return "∞" }
        return String(format: "%.2f", value)
    }

    /// Connected-vs-swarm-total peer count, e.g. "3/12", or just "3" when the
    /// total is unknown (`-1` — no tracker stats reported yet).
    static func peerCount(connected: Int, total: Int) -> String {
        total == -1 ? "\(connected)" : "\(connected)/\(total)"
    }

    /// Transmission ETA: -1 unknown, -2 not applicable, else seconds remaining.
    static func eta(_ seconds: Int) -> String {
        switch seconds {
        case ..<(-1): return ""
        case -1: return "∞"
        case 0: return String(localized: "Done")
        default: return duration(seconds)
        }
    }

    /// Two-unit elapsed or remaining time, e.g. `3d 4h`.
    static func duration(_ seconds: Int) -> String {
        let d = seconds / 86400
        let h = (seconds % 86400) / 3600
        let m = (seconds % 3600) / 60
        let s = seconds % 60
        if d > 0 { return String(localized: "\(d)d \(h)h") }
        if h > 0 { return String(localized: "\(h)h \(m)m") }
        if m > 0 { return String(localized: "\(m)m \(s)s") }
        return String(localized: "\(s)s")
    }

    /// Compact, region-aware numeric date (e.g. `6/13/26`). Used for the Added
    /// column when it's narrow.
    static func compactDate(_ epoch: Double) -> String {
        guard epoch > 0 else { return "—" }
        let d = Date(timeIntervalSince1970: epoch)
        return DateFormatter.localizedString(from: d, dateStyle: .short, timeStyle: .none)
    }

    /// Compact numeric date *with* time (e.g. `6/13/26 3:45 PM`), region-aware.
    /// The middle Added-column form between `compactDate` and the full `date`.
    /// The date and time parts are formatted separately and joined with a space so
    /// there's no locale date/time separator (the comma in `6/13/26, 3:45 PM`).
    static func compactDateTime(_ epoch: Double) -> String {
        guard epoch > 0 else { return "—" }
        let d = Date(timeIntervalSince1970: epoch)
        let date = DateFormatter.localizedString(from: d, dateStyle: .short, timeStyle: .none)
        let time = DateFormatter.localizedString(from: d, dateStyle: .none, timeStyle: .short)
        return "\(date) \(time)"
    }

    /// Full date + time (e.g. `Jun 13, 2026, 3:45 PM`). The default Added-column
    /// rendering, shown when the column is wide enough.
    static func date(_ epoch: Double) -> String {
        guard epoch > 0 else { return "—" }
        let d = Date(timeIntervalSince1970: epoch)
        return DateFormatter.localizedString(from: d, dateStyle: .medium, timeStyle: .short)
    }

    @MainActor static let relativeFormatter: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.dateTimeStyle = .numeric
        return f
    }()

    /// How long ago `epoch` was (e.g. `5 minutes ago`), for the Added (Relative)
    /// column. A time at or ahead of `now` (daemon clock skew) reads "1 second ago":
    /// the numeric style would say "in 0 seconds" or "in …".
    @MainActor static func relativeDate(_ epoch: Double, relativeTo now: Date = Date(),
                             formatter: RelativeDateTimeFormatter = relativeFormatter) -> String {
        guard epoch > 0, epoch.isFinite else { return "—" }
        let d = min(Date(timeIntervalSince1970: epoch), now.addingTimeInterval(-1))
        return formatter.localizedString(for: d, relativeTo: now)
    }

    /// Full date + time, used in the detail pane.
    static func dateTime(_ epoch: Double) -> String {
        guard epoch > 0 else { return "—" }
        let d = Date(timeIntervalSince1970: epoch)
        return DateFormatter.localizedString(from: d, dateStyle: .long, timeStyle: .medium)
    }
}

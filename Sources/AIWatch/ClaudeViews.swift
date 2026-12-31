import SwiftUI

/// Keeps the Claude Code activity counts current: a count at launch, then every fifteen minutes,
/// always on a background thread. The first count on a Mac with years of records can take minutes.
final class ClaudeActivityStore: ObservableObject {
    @Published var stats: TokenStats?
    @Published var scanning = false
    @Published var lastScan: Date?
    /// False when this Mac has no Claude Code records at all.
    @Published var hasRecords = FileManager.default.fileExists(atPath: ClaudeActivityPaths.projects)

    private var lastAttempt = Date.distantPast
    private var demo = false
    private let queue = DispatchQueue(label: "aiwatch.claude-activity", qos: .utility)
    static let interval: TimeInterval = 900

    /// Called from the monitor's tick. Cheap unless a count is due.
    func refreshIfDue(enabled: Bool, now: Date) {
        guard enabled, !demo, !scanning, now.timeIntervalSince(lastAttempt) >= Self.interval else { return }
        scan(now: now)
    }

    func scanNow() {
        guard !demo, !scanning else { return }
        scan(now: Date())
    }

    private func scan(now: Date) {
        lastAttempt = now
        hasRecords = FileManager.default.fileExists(atPath: ClaudeActivityPaths.projects)
        guard hasRecords else { stats = nil; return }
        scanning = true
        queue.async {
            let ok = (try? TranscriptScanner().scan()) != nil
            let fresh = TokenStatsDB().stats()
            DispatchQueue.main.async {
                self.scanning = false
                if ok { self.lastScan = Date() }
                if let fresh, fresh != self.stats { self.stats = fresh }
            }
        }
    }

    /// Made-up figures for screenshots. Nothing is read or written.
    func showDemo() {
        demo = true
        hasRecords = true
        lastScan = Date()
        stats = TokenStats(
            today: TokenWindowStats(turns: 412, input: 9_800, output: 486_000, cacheRead: 61_000_000, cacheCreation: 2_400_000, cost: 58.40),
            week: TokenWindowStats(turns: 3_105, input: 71_000, output: 3_420_000, cacheRead: 455_000_000, cacheCreation: 18_000_000, cost: 431.75),
            month: TokenWindowStats(turns: 11_870, input: 262_000, output: 12_900_000, cacheRead: 1_720_000_000, cacheCreation: 66_000_000, cost: 1_604.20),
            newestTurn: Date())
    }
}

func clockText(_ date: Date) -> String {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = "h:mm a"
    return f.string(from: date).lowercased()
}

/// The Claude tab: what Claude Code did on this Mac today, in 7 days and in 30.
struct ClaudeTab: View {
    @ObservedObject var monitor: Monitor
    @ObservedObject var settings: Settings

    var body: some View {
        #if AIWATCH_PLUS
        PlusClaudeTab(monitor: monitor, settings: settings)
        #else
        ClaudeActivityView(store: monitor.claude, settings: settings)
        #endif
    }
}

struct ClaudeActivityView: View {
    @Environment(\.ui) var ui
    @ObservedObject var store: ClaudeActivityStore
    @ObservedObject var settings: Settings

    var body: some View {
        let dollars = settings.data.showDollarEstimates
        VStack(alignment: .leading, spacing: ui.s(10)) {
            if !settings.data.countClaudeActivity {
                Card {
                    Text("Counting is turned off").font(ui.font(13, .medium))
                    note("Turn on \u{201C}Count Claude Code activity\u{201D} in Settings to see replies and tokens here.")
                }
            } else if let t = store.stats {
                HStack(spacing: ui.s(8)) {
                    Tile(title: "Replies today", value: t.today.turns.formatted(), icon: "bubble.left.fill", tint: .blue)
                    if dollars {
                        Tile(title: "Worth at API prices", value: money(t.today.cost), icon: "dollarsign.circle.fill", tint: .purple)
                    } else {
                        Tile(title: "Written today", value: formatTokenCount(t.today.output), icon: "text.alignleft", tint: .purple)
                    }
                }
                Card(title: "Claude Code on this Mac") {
                    row("", "Replies", "Written", dollars ? "API value" : "Read", header: true)
                    line("Today", t.today, dollars)
                    line("7 days", t.week, dollars)
                    line("30 days", t.month, dollars)
                }
                Card {
                    note(dollars
                        ? "Counted from Claude Code's own records on this Mac. \u{201C}Written\u{201D} is what Claude produced, in tokens (about three quarters of a word each). The dollar figure is what the same work would cost at API list prices. It is not a bill: a subscription plan does not charge it."
                        : "Counted from Claude Code's own records on this Mac. \u{201C}Written\u{201D} is what Claude produced and \u{201C}Read\u{201D} is what it was sent, both in tokens (about three quarters of a word each).")
                    countRow(t.newestTurn)
                }
            } else if !store.hasRecords {
                Card {
                    Text("Claude Code has not been used on this Mac").font(ui.font(13, .medium))
                    note("This tab adds up the replies and tokens from Claude Code's own records. It fills in once Claude Code has run here.")
                }
            } else {
                Card {
                    Text(store.scanning ? "Counting\u{2026}" : "Nothing counted yet").font(ui.font(13, .medium))
                    note("This tab adds up what Claude Code has done on this Mac. The first count reads every record and can take several minutes.")
                    countRow(nil)
                }
            }
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(ui.font(11.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private func countRow(_ newest: Date?) -> some View {
        HStack(spacing: ui.s(8)) {
            PillButton(title: store.scanning ? "Counting\u{2026}" : "Count again", icon: "arrow.triangle.2.circlepath") { store.scanNow() }
            if let last = store.lastScan {
                Text("Last counted \(clockText(last))").font(ui.font(11.5)).foregroundStyle(.secondary)
            } else if let newest {
                Text("Newest reply \(clockText(newest))").font(ui.font(11.5)).foregroundStyle(.secondary)
            }
        }
    }

    private func money(_ v: Double) -> String {
        v >= 1000 ? "$" + Int(v.rounded()).formatted() : String(format: "$%.2f", v)
    }

    private func line(_ name: String, _ w: TokenWindowStats, _ dollars: Bool) -> some View {
        row(name, w.turns.formatted(), formatTokenCount(w.output),
            dollars ? money(w.cost) : formatTokenCount(w.input + w.cacheRead + w.cacheCreation))
    }

    private func row(_ a: String, _ b: String, _ c: String, _ d: String, header: Bool = false) -> some View {
        HStack {
            Text(a).frame(maxWidth: .infinity, alignment: .leading)
            Text(b).frame(width: ui.s(82), alignment: .trailing)
            Text(c).frame(width: ui.s(82), alignment: .trailing)
            Text(d).frame(width: ui.s(92), alignment: .trailing)
        }
        .font(header ? ui.font(10.5, .medium) : ui.font(13))
        .monospacedDigit()
        .foregroundStyle(header ? Color.secondary : Color.primary)
    }
}

// MARK: Weekly summary

/// One notification a week: what AI cost this Mac over the last seven days.
enum WeeklySummary {
    static let defaultsKey = "weeklySummary.lastSent"

    /// The week a moment belongs to, as "2026-W53". One summary is sent per key.
    static func weekKey(_ date: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.yearForWeekOfYear, .weekOfYear], from: date)
        return String(format: "%04d-W%02d", c.yearForWeekOfYear ?? 0, c.weekOfYear ?? 0)
    }

    /// Due on Monday from 9 in the morning, once, and only with at least three days of record.
    static func isDue(now: Date, lastSent: String?, daysRecorded: Int, calendar: Calendar = .current) -> Bool {
        let c = calendar.dateComponents([.weekday, .hour], from: now)
        guard c.weekday == 2, (c.hour ?? 0) >= 9, daysRecorded >= 3 else { return false }
        return lastSent != weekKey(now, calendar: calendar)
    }

    static func text(_ s: HistorySummary) -> (title: String, body: String) {
        var parts = ["AI tools used \(energyText(s.ai.energyWh))"]
        if s.system.systemWh > 0 { parts[0] += ", \(Int((s.aiShareOfEnergy * 100).rounded()))% of this Mac's energy" }
        parts.append("\(coreHoursText(s.ai.cpuCoreSeconds)) of processor time")
        if s.system.peakAIMemoryGB > 0 { parts.append(String(format: "a peak of %.1f GB of memory", s.system.peakAIMemoryGB)) }
        var body = parts.joined(separator: ", ") + "."
        if let top = s.tools.first { body += " Busiest: \(top.name)." }
        return ("AI on this Mac, last 7 days", body)
    }
}

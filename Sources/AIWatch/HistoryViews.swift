import SwiftUI
import Charts

func energyText(_ wh: Double) -> String {
    if wh >= 1000 { return String(format: "%.2f kWh", wh / 1000) }
    if wh >= 100 { return String(format: "%.0f Wh", wh) }
    return String(format: "%.1f Wh", wh)
}

func coreHoursText(_ coreSeconds: Double) -> String {
    let h = coreSeconds / 3600
    return h >= 100 ? String(format: "%.0f core-h", h) : String(format: "%.1f core-h", h)
}

func durationText(_ seconds: Double) -> String {
    let m = Int((seconds / 60).rounded())
    if m < 1 { return seconds >= 1 ? "under 1 min" : "0 min" }
    if m < 60 { return "\(m) min" }
    if m < 60 * 48 { return "\(m / 60) h \(m % 60) min" }
    return "\(m / 1440) d \(m % 1440 / 60) h"
}

/// A two-part bar: the AI share against everything else.
struct SplitBar: View {
    @Environment(\.ui) var ui
    let label: String
    let ai: Double
    let total: Double
    let text: (Double) -> String

    var body: some View {
        let whole = max(total, ai, 0.000001)
        let share = min(1, max(0, ai / whole))
        VStack(alignment: .leading, spacing: ui.s(3)) {
            HStack {
                Text(label).font(ui.font(12, .medium))
                Spacer()
                Text("AI \(text(ai))").foregroundStyle(.purple)
                Text("·").foregroundStyle(.secondary)
                Text("other \(text(max(0, total - ai)))").foregroundStyle(.secondary)
            }
            .font(ui.font(11.5)).monospacedDigit().lineLimit(1)
            GeometryReader { g in
                HStack(spacing: 1) {
                    Rectangle().fill(Color.purple).frame(width: max(share > 0 ? 2 : 0, g.size.width * share))
                    Rectangle().fill(Color.secondary.opacity(0.35))
                }
                .clipShape(Capsule())
            }.frame(height: ui.s(8))
            Text("\(Int((share * 100).rounded()))% AI").font(ui.font(10.5)).foregroundStyle(.secondary)
        }
    }
}

/// Long-term record: what AI work has cost this Mac today, this week, this month and in all.
struct HistoryTab: View {
    @Environment(\.ui) var ui
    @ObservedObject var monitor: Monitor
    @State private var range = HistoryRange.today
    @State private var confirmingReset = false

    private static let dateFormat: DateFormatter = { let f = DateFormatter(); f.dateStyle = .medium; return f }()
    private static let dayFormat: DateFormatter = { let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; return f }()

    var body: some View {
        let now = Date()
        let s = monitor.archive.summary(range, now: now)
        VStack(alignment: .leading, spacing: ui.s(11)) {
            Segmented(options: HistoryRange.allCases.map { ($0, $0.label) }, selection: $range)

            HStack(spacing: ui.s(8)) {
                Tile(title: "AI energy", value: energyText(s.ai.energyWh), icon: "bolt.fill", tint: .orange)
                Tile(title: "Share of the Mac", value: s.system.systemWh > 0 ? "\(Int((s.aiShareOfEnergy * 100).rounded()))%" : "n/a", icon: "chart.pie.fill", tint: .purple)
            }
            HStack(spacing: ui.s(8)) {
                Tile(title: "AI processor", value: coreHoursText(s.ai.cpuCoreSeconds), icon: "cpu", tint: .blue)
                Tile(title: "Peak AI memory", value: String(format: "%.1f GB", s.system.peakAIMemoryGB), icon: "memorychip", tint: .green)
            }

            if s.system.sampledSeconds < 1 && s.tools.isEmpty {
                Card {
                    Text("Nothing recorded yet").font(ui.font(13, .medium))
                    Text("AI Watch adds to this record while it runs. Totals appear within a minute.")
                        .font(ui.font(11.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Card(title: "AI versus everything else") {
                    SplitBar(label: "Energy", ai: s.ai.energyWh, total: max(s.system.systemWh, s.ai.energyWh), text: energyText)
                    if let all = s.system.allCpuCoreSeconds, all > 0 {
                        SplitBar(label: "Processor", ai: s.ai.cpuCoreSeconds, total: max(all, s.ai.cpuCoreSeconds), text: coreHoursText)
                    }
                    Text("Energy compares AI tools, and what they launched, with everything the Mac used, the screen included.")
                        .font(ui.font(10.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }

                if range == .week || range == .month {
                    Card(title: "Each day") { dayChart(monitor.archive.days(last: range == .week ? 7 : 30, now: now)) }
                }

                ForEach(s.tools) { tool in toolCard(tool) }

                Card(title: "Power") {
                    row("Mac was awake with AI Watch running", durationText(s.system.sampledSeconds))
                    row("Used by the Mac", energyText(s.system.systemWh))
                    if PowerReader.hasBattery {
                        row("Delivered by the charger", energyText(s.system.adapterWh))
                        row("Draining while plugged in", s.system.drainOnACSeconds > 0
                            ? "\(durationText(s.system.drainOnACSeconds)), \(energyText(s.system.batteryDrainOnACWh))" : "none")
                    }
                    row("Alarms", "\(s.system.alarms)")
                }
            }

            Card {
                HStack {
                    Text("Recording since \(Self.dateFormat.string(from: monitor.archive.since))")
                        .font(ui.font(11.5)).foregroundStyle(.secondary)
                    Spacer()
                    if confirmingReset {
                        PillButton(title: "Cancel") { confirmingReset = false }
                        PillButton(title: "Erase all history", prominent: true) { monitor.resetHistory(); confirmingReset = false }
                    } else {
                        PillButton(title: "Reset", icon: "arrow.counterclockwise") { confirmingReset = true }
                    }
                }
                if confirmingReset {
                    Text("This erases every day on record and starts again from now. It cannot be undone.")
                        .font(ui.font(11)).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func row(_ k: String, _ v: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(k).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: ui.s(8))
            Text(v).monospacedDigit().multilineTextAlignment(.trailing)
        }.font(ui.font(12))
    }

    private struct Bar: Identifiable { let id: String; let date: Date; let part: String; let wh: Double }

    private func dayChart(_ days: [DayRecord]) -> some View {
        var bars: [Bar] = []
        for d in days {
            guard let date = Self.dayFormat.date(from: d.day) else { continue }
            let aiWh = d.aiTotals.energyWh
            bars.append(Bar(id: d.day + "a", date: date, part: "AI", wh: aiWh))
            bars.append(Bar(id: d.day + "o", date: date, part: "Everything else", wh: max(0, d.system.systemWh - aiWh)))
        }
        return Chart(bars) { b in
            BarMark(x: .value("Day", b.date, unit: .day), y: .value("Wh", b.wh))
                .foregroundStyle(by: .value("Part", b.part))
        }
        .chartForegroundStyleScale(["AI": Color.purple, "Everything else": Color.secondary.opacity(0.35)])
        .chartXAxis { AxisMarks(values: .automatic(desiredCount: 4)) { _ in
            AxisGridLine(); AxisValueLabel(format: .dateTime.month(.abbreviated).day()).font(ui.font(9.5)) } }
        .chartYAxis { AxisMarks { _ in AxisGridLine(); AxisValueLabel().font(ui.font(9.5)) } }
        .chartLegend(position: .bottom, spacing: ui.s(4)) {
            HStack(spacing: ui.s(12)) {
                HStack(spacing: ui.s(4)) { Circle().fill(Color.purple).frame(width: ui.s(7), height: ui.s(7)); Text("AI") }
                HStack(spacing: ui.s(4)) { Circle().fill(Color.secondary.opacity(0.5)).frame(width: ui.s(7), height: ui.s(7)); Text("Everything else") }
                Spacer()
                Text("watt-hours a day")
            }.font(ui.font(10.5)).foregroundStyle(.secondary)
        }
        .frame(height: ui.s(120))
    }

    private func toolCard(_ tool: ToolSummary) -> some View {
        let kind = AITool.Kind(rawValue: tool.kind) ?? .codingAgent
        let named = tool.projects.filter { !$0.name.isEmpty }
        return Card {
            HStack(spacing: ui.s(8)) {
                Image(systemName: kind.icon).font(ui.font(13)).foregroundStyle(kind.tint).frame(width: ui.s(20))
                VStack(alignment: .leading, spacing: 0) {
                    Text(tool.name).font(ui.font(13.5, .semibold)).lineLimit(1)
                    Text("running \(durationText(tool.totals.activeSeconds))  ·  average \(String(format: "%.1f GB", tool.totals.averageMemoryGB))")
                        .font(ui.font(10.5)).foregroundStyle(.secondary)
                }
                Spacer(minLength: 2)
                figures(tool.totals, bold: true)
            }
            ForEach(named.prefix(6)) { p in
                HStack(spacing: ui.s(6)) {
                    Image(systemName: "folder").font(ui.font(10)).foregroundStyle(.secondary).frame(width: ui.s(16))
                    Text(p.name).font(ui.font(12)).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 2)
                    figures(p.totals, bold: false)
                }
                .padding(.leading, ui.s(4))
            }
            if named.count > 6 {
                Text("and \(named.count - 6) more projects").font(ui.font(10.5)).foregroundStyle(.secondary).padding(.leading, ui.s(24))
            }
        }
    }

    private func figures(_ t: UsageTotals, bold: Bool) -> some View {
        HStack(spacing: ui.s(8)) {
            Text(coreHoursText(t.cpuCoreSeconds)).foregroundStyle(bold ? Color.blue : Color.secondary)
            Text(energyText(t.energyWh)).frame(minWidth: ui.s(56), alignment: .trailing).foregroundStyle(bold ? Color.orange : Color.primary)
        }
        .font(ui.font(bold ? 12.5 : 11.5, bold ? .semibold : .regular)).monospacedDigit().lineLimit(1)
    }
}

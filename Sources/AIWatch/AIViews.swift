import SwiftUI

func bytesText(_ b: UInt64) -> String {
    let gb = Double(b) / 1_073_741_824
    if gb >= 10 { return String(format: "%.0f GB", gb) }
    if gb >= 1 { return String(format: "%.1f GB", gb) }
    return String(format: "%.0f MB", Double(b) / 1_048_576)
}

func cpuText(_ percent: Double) -> String { String(format: "%.0f%%", percent < 0.5 ? 0 : percent) }

extension AITool.Kind {
    var icon: String {
        switch self {
        case .cloudAssistant: return "bubble.left.and.bubble.right.fill"
        case .codingAgent: return "terminal.fill"
        case .localModel: return "cpu.fill"
        case .editor: return "chevron.left.forwardslash.chevron.right"
        }
    }
    var tint: Color {
        switch self {
        case .cloudAssistant: return .purple
        case .codingAgent: return .blue
        case .localModel: return .green
        case .editor: return .orange
        }
    }
}

/// The AI tab: what AI tools, and everything they launched, are costing this Mac right now.
struct AITab: View {
    @Environment(\.ui) var ui
    @ObservedObject var ai: AIMonitor
    @ObservedObject var monitor: Monitor
    @State private var open: Set<String> = []     // session ids showing their processes
    @State private var showAll: Set<String> = []  // tool ids showing every session

    var body: some View {
        let s = ai.stats
        let sys = ai.system
        VStack(alignment: .leading, spacing: ui.s(11)) {
            HStack(spacing: ui.s(8)) {
                Tile(title: "AI processor", value: cpuText(s.totalCPU), icon: "cpu", tint: .blue)
                Tile(title: "AI memory", value: String(format: "%.1f GB", s.totalMemoryGB), icon: "memorychip", tint: .purple)
            }
            HStack(spacing: ui.s(8)) {
                Tile(title: "AI graphics", value: ai.gpu.available ? cpuText(s.totalGPU * 100) : "n/a", icon: "square.stack.3d.up.fill", tint: .green)
                Tile(title: "AI power", value: s.hasEnergy ? watts(s.totalPowerW) : "n/a", icon: "bolt.fill", tint: .orange)
            }

            HStack(spacing: ui.s(6)) {
                chip("Pressure", sys.memoryPressure.rawValue.capitalized,
                     sys.memoryPressure == .normal ? .green : sys.memoryPressure == .warning ? .orange : .red)
                chip("Swap", bytesText(sys.swapUsedBytes), sys.swapUsedBytes > 4 << 30 ? .orange : .secondary)
                chip("Graphics", ai.gpu.available ? "\(Int((ai.gpu.deviceUtilization * 100).rounded()))%" : "n/a", .secondary)
                if let ne = sys.neuralEnginePowerW { chip("Neural Engine", String(format: "%.1f W", ne), .secondary) }
                if sys.thermalState != "nominal" { chip("Heat", sys.thermalState.capitalized, .orange) }
            }

            Card(title: "AI versus everything else") {
                SplitBar(label: "Processor", ai: s.totalCPU, total: max(s.allCPU, s.totalCPU), text: cpuText)
                SplitBar(label: "Memory", ai: s.totalMemoryGB, total: max(s.allMemoryGB, s.totalMemoryGB), text: { String(format: "%.1f GB", $0) })
                if ai.gpu.available {
                    SplitBar(label: "Graphics", ai: s.totalGPU * 100, total: max(s.allGPU, s.totalGPU) * 100, text: cpuText)
                }
                if s.allPowerW > 0.05 {
                    SplitBar(label: "Power used by apps", ai: s.totalPowerW, total: max(s.allPowerW, s.totalPowerW), text: { watts($0) })
                }
            }

            if ai.tools.isEmpty {
                Card {
                    Text("No AI tools are running").font(ui.font(13, .medium))
                    Text("Claude, Codex, Cursor, Ollama, LM Studio and others appear here when they start, each with everything it launches.")
                        .font(ui.font(11.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            ForEach(ai.tools) { tool in toolCard(tool) }

            Text("Each session counts the tool itself plus every test, build and script it started. Orange is watts, blue is processor (100% is one core), green G is graphics." + (sys.neuralEnginePowerW == nil ? " Neural Engine use is not shown: this version of macOS does not report it." : " Neural Engine power is for the whole chip: macOS does not report it per app."))
                .font(ui.font(10.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func memoryBar(_ s: AIStats, _ sys: SystemSnapshot) -> some View {
        let total = Double(sys.memoryTotalBytes)
        let aiBytes = min(total, s.totalMemoryGB * 1_073_741_824)
        let used = min(total, max(Double(sys.memoryUsedBytes), aiBytes))
        return VStack(alignment: .leading, spacing: ui.s(5)) {
            HStack {
                Text("Memory").font(ui.font(13, .medium))
                Spacer()
                Text("AI \(Int((aiBytes / total * 100).rounded()))%  ·  all apps \(Int((used / total * 100).rounded()))% of \(bytesText(sys.memoryTotalBytes))")
                    .font(ui.font(12)).monospacedDigit().foregroundStyle(.secondary)
            }
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.secondary.opacity(0.18))
                    Capsule().fill(Color.secondary.opacity(0.45)).frame(width: max(4, g.size.width * used / total))
                    Capsule().fill(Color.purple).frame(width: max(4, g.size.width * aiBytes / total))
                }
            }.frame(height: ui.s(9))
        }
    }

    private func chip(_ label: String, _ value: String, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label).font(ui.font(9.5)).foregroundStyle(.secondary)
            Text(value).font(ui.font(12, .semibold)).monospacedDigit().foregroundStyle(color == .secondary ? Color.primary : color)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, ui.s(8)).padding(.vertical, ui.s(5))
        .background(Color.secondary.opacity(0.09), in: RoundedRectangle(cornerRadius: ui.s(8)))
    }

    private func toolCard(_ tool: AIToolUsage) -> some View {
        let limit = 4
        let sessions = showAll.contains(tool.id) ? tool.sessions : Array(tool.sessions.prefix(limit))
        return Card {
            HStack(spacing: ui.s(8)) {
                Image(systemName: tool.tool.kind.icon).font(ui.font(13)).foregroundStyle(tool.tool.kind.tint)
                    .frame(width: ui.s(20))
                VStack(alignment: .leading, spacing: 0) {
                    Text(tool.tool.name).font(ui.font(13.5, .semibold)).lineLimit(1)
                    Text("\(tool.sessions.count) session\(tool.sessions.count == 1 ? "" : "s")  ·  \(tool.processCount) process\(tool.processCount == 1 ? "" : "es")")
                        .font(ui.font(10.5)).foregroundStyle(.secondary)
                }
                Spacer(minLength: 2)
                figures(cpu: tool.cpuPercent, memory: tool.memoryBytes, power: tool.powerW, gpu: tool.gpuShare, bold: true)
            }
            ForEach(sessions) { session in sessionRow(session) }
            if tool.sessions.count > limit {
                PillButton(title: showAll.contains(tool.id) ? "Show fewer" : "Show all \(tool.sessions.count) sessions") {
                    withAnimation(.snappy(duration: 0.2)) {
                        if showAll.contains(tool.id) { showAll.remove(tool.id) } else { showAll.insert(tool.id) }
                    }
                }
            }
        }
    }

    private func sessionRow(_ session: AISession) -> some View {
        let isOpen = open.contains(session.id)
        return VStack(alignment: .leading, spacing: ui.s(4)) {
            HStack(spacing: ui.s(6)) {
                Image(systemName: isOpen ? "chevron.down" : "chevron.right").font(ui.font(9, .bold)).foregroundStyle(.secondary)
                    .frame(width: ui.s(12))
                Text(session.title.isEmpty ? "Session" : session.title).font(ui.font(12.5)).lineLimit(1).truncationMode(.middle)
                if session.processes.count > 1 {
                    Text("+\(session.processes.count - 1)").font(ui.font(10, .medium)).foregroundStyle(.secondary)
                        .padding(.horizontal, ui.s(5)).background(Color.secondary.opacity(0.15), in: Capsule())
                }
                Spacer(minLength: 2)
                figures(cpu: session.cpuPercent, memory: session.memoryBytes, power: session.powerW, gpu: session.gpuShare, bold: false)
            }
            .contentShape(Rectangle())
            .onTapGesture {
                withAnimation(.snappy(duration: 0.18)) { if isOpen { open.remove(session.id) } else { open.insert(session.id) } }
            }
            if isOpen {
                let top = session.processes.sorted { ($0.memoryBytes, $0.cpuPercent) > ($1.memoryBytes, $1.cpuPercent) }.prefix(8)
                ForEach(Array(top), id: \.pid) { p in
                    HStack(spacing: ui.s(6)) {
                        Text(p.name).font(ui.font(11.5)).foregroundStyle(.secondary).lineLimit(1)
                        Spacer(minLength: 2)
                        figures(cpu: p.cpuPercent, memory: p.memoryBytes, power: p.powerW, gpu: p.gpuShare, bold: false, dim: true)
                    }
                    .padding(.leading, ui.s(18))
                }
                if session.processes.count > 8 {
                    Text("and \(session.processes.count - 8) smaller").font(ui.font(10.5)).foregroundStyle(.secondary).padding(.leading, ui.s(18))
                }
            }
        }
        .padding(.leading, ui.s(4))
    }

    /// CPU and memory always; watts when the Mac reports them; GPU only when it is doing something.
    private func figures(cpu: Double, memory: UInt64, power: Double, gpu: Double, bold: Bool, dim: Bool = false) -> some View {
        HStack(spacing: ui.s(6)) {
            if gpu >= 0.01 {
                Text("G \(Int((gpu * 100).rounded()))%").foregroundStyle(.green)
            }
            if power >= 0.1 { Text(String(format: "%.1f W", power)).foregroundStyle(.orange) }
            Text(cpuText(cpu)).frame(minWidth: ui.s(34), alignment: .trailing)
                .foregroundStyle(cpu >= 100 ? Color.blue : dim ? Color.secondary : Color.primary)
            Text(bytesText(memory)).frame(minWidth: ui.s(46), alignment: .trailing)
                .foregroundStyle(dim ? Color.secondary : Color.primary)
        }
        .font(ui.font(bold ? 12.5 : 11.5, bold ? .semibold : .regular)).monospacedDigit().lineLimit(1)
        .fixedSize().layoutPriority(1)
    }
}

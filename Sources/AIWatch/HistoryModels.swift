import Foundation

// Shared data contracts for the long-term history. The store (HistoryStore.swift) fills and
// saves these; the History tab reads them. Do not change this file without telling the integrator.

/// Running totals for one tool, one project, or everything together.
struct UsageTotals: Codable, Equatable {
    var energyWh = 0.0            // measured per-process energy
    var cpuCoreSeconds = 0.0      // 3600 = one core busy for an hour
    var gpuSeconds = 0.0          // seconds of the whole GPU kept busy
    var memoryGBSeconds = 0.0     // divide by activeSeconds for average memory
    var activeSeconds = 0.0       // time the tool was running at all
    var peakMemoryGB = 0.0

    var averageMemoryGB: Double { activeSeconds > 0 ? memoryGBSeconds / activeSeconds : 0 }

    mutating func add(_ o: UsageTotals) {
        energyWh += o.energyWh; cpuCoreSeconds += o.cpuCoreSeconds; gpuSeconds += o.gpuSeconds
        memoryGBSeconds += o.memoryGBSeconds; activeSeconds += o.activeSeconds
        peakMemoryGB = max(peakMemoryGB, o.peakMemoryGB)
    }
}

/// One tool's use on one day, split by project (the session title; "" when none is known).
struct ToolDay: Codable, Equatable {
    var name: String                       // display name at the time, e.g. "Claude Code"
    var kind: String = ""                  // AITool.Kind raw value
    var totals = UsageTotals()
    var projects: [String: UsageTotals] = [:]
}

/// Whole-Mac figures for one day.
struct SystemDay: Codable, Equatable {
    var sampledSeconds = 0.0               // time the app was running and awake
    var systemWh = 0.0                     // everything the Mac consumed
    var adapterWh = 0.0                    // delivered by the charger
    var batteryDrainOnACWh = 0.0           // taken from the battery while plugged in
    var drainOnACSeconds = 0.0
    var alarms = 0                         // alarm-level alerts fired
    var peakAIMemoryGB = 0.0
    var allCpuCoreSeconds: Double? = nil   // every process, AI or not (optional: added after the first format)
    var allProcessWh: Double? = nil        // measured energy of every process this user can see

    mutating func add(_ o: SystemDay) {
        sampledSeconds += o.sampledSeconds; systemWh += o.systemWh; adapterWh += o.adapterWh
        batteryDrainOnACWh += o.batteryDrainOnACWh; drainOnACSeconds += o.drainOnACSeconds
        alarms += o.alarms; peakAIMemoryGB = max(peakAIMemoryGB, o.peakAIMemoryGB)
        if let v = o.allCpuCoreSeconds { allCpuCoreSeconds = (allCpuCoreSeconds ?? 0) + v }
        if let v = o.allProcessWh { allProcessWh = (allProcessWh ?? 0) + v }
    }
}

/// Everything recorded for one calendar day, in the Mac's own time zone.
struct DayRecord: Codable, Equatable, Identifiable {
    var day: String                        // "2026-12-29"
    var tools: [String: ToolDay] = [:]     // keyed by AITool.id
    var system = SystemDay()
    var id: String { day }

    var aiTotals: UsageTotals {
        var t = UsageTotals()
        for tool in tools.values { t.add(tool.totals) }
        return t
    }
}

enum HistoryRange: String, CaseIterable, Identifiable {
    case today, week, month, lifetime
    var id: String { rawValue }
    var label: String {
        switch self {
        case .today: return "Today"
        case .week: return "7 days"
        case .month: return "30 days"
        case .lifetime: return "All"
        }
    }
}

struct ToolSummary: Equatable, Identifiable {
    var id: String                         // AITool.id
    var name: String
    var kind: String
    var totals: UsageTotals
    var projects: [ProjectSummary]         // largest energy first
}

struct ProjectSummary: Equatable, Identifiable {
    var name: String                       // "" means no project was known
    var totals: UsageTotals
    var id: String { name }
}

/// What the History tab shows for one range.
struct HistorySummary: Equatable {
    var range: HistoryRange
    var from: Date                         // start of the range (for lifetime: install or last reset)
    var dayCount: Int                      // days in the range that have any data
    var ai = UsageTotals()                 // all tools together
    var system = SystemDay()
    var tools: [ToolSummary] = []          // largest energy first
    /// Share of the Mac's energy that AI tools and what they launched account for, 0...1.
    var aiShareOfEnergy: Double { system.systemWh > 0 ? min(1, ai.energyWh / system.systemWh) : 0 }
}

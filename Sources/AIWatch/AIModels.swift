import Foundation

// Shared data contracts for the AI side of AI Watch.
// Each sampler lives in its own file and produces these types. Do not change this file
// without telling the integrator: four modules are written against it at the same time.

/// One running process at one instant.
struct ProcSample: Equatable {
    var pid: Int32
    var ppid: Int32
    var name: String            // short executable name, e.g. "node"
    var path: String            // full executable path, "" when unreadable
    var args: [String] = []     // argv when readable (same-user processes), else []
    var cwd: String = ""        // working folder when readable (same-user processes), else ""
    var startTime: Date         // process start; with pid it identifies a process across pid reuse
    var cpuPercent: Double      // since the previous sample; 100 = one full core
    var memoryBytes: UInt64     // physical footprint (what Activity Monitor calls Memory)
    var energyNanojoules: UInt64 = 0   // cumulative billed energy, 0 when unavailable
    var powerW: Double = 0      // energy delta since the previous sample, in watts; 0 on the first sample
    var gpuShare: Double = 0    // filled in by the integrator from GPUSnapshot
}

/// Graphics processor use at one instant.
struct GPUSnapshot: Equatable {
    var deviceUtilization: Double = 0        // whole GPU, 0...1
    var perPid: [Int32: Double] = [:]        // each process's share of GPU time since the previous sample, 0...1
    var inUseMemoryBytes: UInt64 = 0         // GPU memory in use, 0 when unavailable
    var available = false                    // false when this Mac exposes no GPU statistics
}

/// Whole-machine figures that are not per process.
struct SystemSnapshot: Equatable {
    var cpuTotalPercent: Double = 0          // all cores, 0...100
    var performanceCorePercent: Double? = nil
    var efficiencyCorePercent: Double? = nil
    var memoryTotalBytes: UInt64 = 0
    var memoryUsedBytes: UInt64 = 0          // app + wired + compressed
    var memoryCompressedBytes: UInt64 = 0
    var memoryPressure: MemoryPressure = .normal
    var swapUsedBytes: UInt64 = 0
    var cpuPowerW: Double? = nil             // nil when the Mac does not expose it without admin rights
    var gpuPowerW: Double? = nil
    var neuralEnginePowerW: Double? = nil    // whole chip; there is no per-process figure
    var thermalState: String = "nominal"     // nominal, fair, serious, critical
}

enum MemoryPressure: String, Codable { case normal, warning, critical }

/// A known AI product. `id` is stable and lowercase, e.g. "claude-code".
struct AITool: Equatable, Hashable {
    var id: String
    var name: String          // display name, e.g. "Claude Code"
    var kind: Kind
    enum Kind: String { case cloudAssistant, codingAgent, localModel, editor }
}

/// One working session of a tool: the tool's own process plus everything it launched.
struct AISession: Equatable, Identifiable {
    var id: String                 // stable for the life of the session: "<rootPid>-<rootStartEpoch>"
    var tool: AITool
    var title: String              // best short label: project folder, model name, or "Session 3"
    var rootPid: Int32
    var startTime: Date
    var processes: [ProcSample]    // root first, then descendants
    var cpuPercent: Double { processes.reduce(0) { $0 + $1.cpuPercent } }
    var memoryBytes: UInt64 { processes.reduce(0) { $0 + $1.memoryBytes } }
    var powerW: Double { processes.reduce(0) { $0 + $1.powerW } }
    var gpuShare: Double { processes.reduce(0) { $0 + $1.gpuShare } }
}

/// Everything one tool is doing, across its sessions.
struct AIToolUsage: Equatable, Identifiable {
    var tool: AITool
    var sessions: [AISession]
    var id: String { tool.id }
    var cpuPercent: Double { sessions.reduce(0) { $0 + $1.cpuPercent } }
    var memoryBytes: UInt64 { sessions.reduce(0) { $0 + $1.memoryBytes } }
    var powerW: Double { sessions.reduce(0) { $0 + $1.powerW } }
    var gpuShare: Double { sessions.reduce(0) { $0 + $1.gpuShare } }
    var processCount: Int { sessions.reduce(0) { $0 + $1.processes.count } }
}

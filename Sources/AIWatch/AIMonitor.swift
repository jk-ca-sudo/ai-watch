import Foundation
import Combine

/// What the alert rules and the menu bar need to know about AI activity, boiled down.
struct AIStats: Equatable {
    var totalCPU = 0.0            // percent, 100 = one core
    var totalMemoryGB = 0.0
    var totalPowerW = 0.0
    var totalGPU = 0.0            // 0...1
    var topMemorySession: Named? = nil
    var topPowerSession: Named? = nil     // by watts when the Mac reports energy, else by CPU
    var topCPUProcess: Named? = nil       // busiest single process inside any AI session
    var pressure = MemoryPressure.normal
    var swapGB = 0.0
    var hasEnergy = false
    // Every process on the Mac, AI or not, for the AI-versus-everything-else comparison.
    var allCPU = 0.0              // percent, 100 = one core
    var allPowerW = 0.0           // measured energy of every process this user can see
    var allMemoryGB = 0.0         // memory in use across the Mac
    var allGPU = 0.0              // whole GPU, 0...1
    var sampledAt = Date.distantPast      // when these figures were measured
    var busyProcesses: [Tracked] = []     // every process in an AI session at 50% of a core or more
    var sessions: [Tracked] = []          // every AI session holding 1 GB or more

    /// A figure tied to one process or session, so a rule can require that the SAME one stays over its limit.
    struct Tracked: Equatable {
        var id: String
        var label: String
        var value: Double
    }

    struct Named: Equatable {
        var label: String          // e.g. "Claude Code (ai-watch)"
        var value: Double
    }
}

struct AIHistoryPoint: Identifiable {
    let id: Int
    let time: Date
    let cpu: Double
    let memoryGB: Double
    let powerW: Double
}

/// Samples processes, the GPU and the system off the main thread, groups them into AI tools
/// and sessions, and publishes the result.
final class AIMonitor: ObservableObject {
    @Published private(set) var tools: [AIToolUsage] = []
    @Published private(set) var system = SystemSnapshot()
    @Published private(set) var gpu = GPUSnapshot()
    @Published private(set) var stats = AIStats()
    @Published private(set) var history: [AIHistoryPoint] = []
    @Published private(set) var lastSampleCostMs = 0.0

    private let processes = ProcessSampler()
    private let gpuSampler = GPUSampler()
    private let systemSampler = SystemSampler()
    private let queue = DispatchQueue(label: "aiwatch.sampling", qos: .utility)
    private var busy = false
    /// Set on the sampling queue by collect(), read on the main queue right after it returns.
    private var pending: (tools: [AIToolUsage], interval: TimeInterval, stats: AIStats)?
    /// Called on the main queue after each sample, for the history.
    var onSample: (([AIToolUsage], TimeInterval, AIStats, Date) -> Void)?
    private var lastRefresh = 0.0     // system uptime, so a clock change cannot trigger a double sample
    private var nextPoint = 0

    /// Called from the main timer; does nothing until `interval` has passed since the last sample.
    func refreshIfDue(interval: TimeInterval, historyMinutes: Double) {
        let now = Date()
        let uptime = ProcessInfo.processInfo.systemUptime
        guard !frozen, !busy, uptime - lastRefresh >= interval - 0.05 else { return }
        busy = true
        lastRefresh = uptime
        queue.async { [weak self] in
            guard let self else { return }
            let t0 = DispatchTime.now().uptimeNanoseconds
            let result = self.collect()
            let ms = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000
            DispatchQueue.main.async {
                self.tools = result.tools
                self.system = result.system
                self.gpu = result.gpu
                self.stats = result.stats
                if let p = self.pending { self.lastGrouped = p.tools; self.lastInterval = p.interval; self.onSample?(p.tools, p.interval, p.stats, now) }
                self.lastSampleCostMs = ms
                self.history.append(AIHistoryPoint(id: self.nextPoint, time: now, cpu: result.stats.totalCPU,
                                                   memoryGB: result.stats.totalMemoryGB, powerW: result.stats.totalPowerW))
                self.nextPoint += 1
                let cutoff = now.addingTimeInterval(-historyMinutes * 60)
                if let keep = self.history.firstIndex(where: { $0.time >= cutoff }), keep > 0 { self.history.removeFirst(keep) }
                self.busy = false
            }
        }
    }

    /// True while showing made-up figures (for screenshots), so real sampling does not replace them.
    private(set) var frozen = false

    /// Fills the tab with made-up tools and projects. Public screenshots must never show the
    /// owner's real project names.
    func showDemo() {
        frozen = true
        let t0 = Date().addingTimeInterval(-5400)
        var pid: Int32 = 4000
        func proc(_ name: String, cpu: Double, mb: UInt64, w: Double, gpu: Double = 0) -> ProcSample {
            pid += 1
            return ProcSample(pid: pid, ppid: 1, name: name, path: "", startTime: t0, cpuPercent: cpu, memoryBytes: mb << 20, powerW: w, gpuShare: gpu)
        }
        func session(_ tool: AITool, _ title: String, _ procs: [ProcSample], minutesAgo: Double) -> AISession {
            AISession(id: "\(procs[0].pid)-0", tool: tool, title: title, rootPid: procs[0].pid,
                      startTime: Date().addingTimeInterval(-minutesAgo * 60), processes: procs)
        }
        let claude = AITool(id: "claude-code", name: "Claude Code", kind: .codingAgent)
        let codex = AITool(id: "codex", name: "Codex", kind: .codingAgent)
        let ollama = AITool(id: "ollama", name: "Ollama", kind: .localModel)
        let cursor = AITool(id: "cursor", name: "Cursor", kind: .editor)
        let desktop = AITool(id: "claude-desktop", name: "Claude", kind: .cloudAssistant)
        let demo = [
            AIToolUsage(tool: claude, sessions: [
                session(claude, "storefront-api", [proc("claude", cpu: 38, mb: 610, w: 2.9), proc("zsh", cpu: 0, mb: 6, w: 0),
                    proc("python3.13", cpu: 96, mb: 1480, w: 7.2), proc("pytest", cpu: 99, mb: 920, w: 7.6), proc("pytest", cpu: 97, mb: 905, w: 7.4),
                    proc("postgres", cpu: 12, mb: 340, w: 0.8)], minutesAgo: 84),
                session(claude, "mobile-app", [proc("claude", cpu: 21, mb: 540, w: 1.6), proc("node", cpu: 64, mb: 1210, w: 4.4),
                    proc("swift-build", cpu: 188, mb: 2260, w: 13.1)], minutesAgo: 41),
                session(claude, "docs-site", [proc("claude", cpu: 2, mb: 410, w: 0.2)], minutesAgo: 12)]),
            AIToolUsage(tool: ollama, sessions: [
                session(ollama, "llama3.3", [proc("ollama", cpu: 9, mb: 180, w: 0.6), proc("ollama runner", cpu: 142, mb: 21400, w: 18.3, gpu: 0.62)], minutesAgo: 30)]),
            AIToolUsage(tool: cursor, sessions: [
                session(cursor, "storefront-web", [proc("Cursor", cpu: 14, mb: 780, w: 1.1, gpu: 0.03), proc("Cursor Helper (Renderer)", cpu: 22, mb: 1340, w: 1.7, gpu: 0.02),
                    proc("Cursor Helper (Plugin)", cpu: 8, mb: 690, w: 0.6)], minutesAgo: 190)]),
            AIToolUsage(tool: codex, sessions: [
                session(codex, "data-pipeline", [proc("codex", cpu: 17, mb: 290, w: 1.2), proc("cargo", cpu: 74, mb: 860, w: 5.1)], minutesAgo: 26)]),
            AIToolUsage(tool: desktop, sessions: [
                session(desktop, "App and helpers", [proc("Claude", cpu: 3, mb: 420, w: 0.2), proc("Claude Helper (Renderer)", cpu: 4, mb: 510, w: 0.3)], minutesAgo: 300)]),
        ]
        var sys = SystemSnapshot()
        sys.memoryTotalBytes = 64 << 30; sys.memoryUsedBytes = 47 << 30; sys.memoryCompressedBytes = 5 << 30
        sys.swapUsedBytes = 2 << 30; sys.cpuTotalPercent = 61; sys.gpuPowerW = 14
        var g = GPUSnapshot(); g.available = true; g.deviceUtilization = 0.71
        var st = AIMonitor.summarize(demo, system: sys)
        st.allCPU = st.totalCPU + 148; st.allPowerW = st.totalPowerW + 9.4
        st.allMemoryGB = 47; st.allGPU = 0.71
        tools = demo; system = sys; gpu = g; stats = st
    }

    /// One synchronous pass. Used by the background queue and by `--ai-probe`.
    /// Sessions as grouped, with safe names but before display folding. The history records these.
    private(set) var lastGrouped: [AIToolUsage] = []
    /// Seconds covered by the latest sample (the gap since the one before).
    private(set) var lastInterval: TimeInterval = 0
    private var lastCollect = 0.0

    func collect() -> (tools: [AIToolUsage], system: SystemSnapshot, gpu: GPUSnapshot, stats: AIStats) {
        var procs = processes.sample()
        let gpu = gpuSampler.sample()
        if !gpu.perPid.isEmpty {
            for i in procs.indices { if let share = gpu.perPid[procs[i].pid] { procs[i].gpuShare = share } }
        }
        let grouped = AIClassifier.group(procs)
        let system = systemSampler.sample()
        // Alert figures come from the sessions as grouped, before any folding for display,
        // so two separate sessions are never added together to cross a limit.
        var stats = AIMonitor.summarize(AIMonitor.retitle(grouped), system: system)
        stats.allCPU = procs.reduce(0) { $0 + $1.cpuPercent }
        stats.allPowerW = procs.reduce(0) { $0 + $1.powerW }
        stats.allMemoryGB = Double(system.memoryUsedBytes) / 1_073_741_824
        stats.allGPU = gpu.deviceUtilization
        let up = ProcessInfo.processInfo.systemUptime
        let gap = lastCollect > 0 ? up - lastCollect : 0
        lastCollect = up
        let named = grouped.map { usage in
            AIToolUsage(tool: usage.tool, sessions: usage.sessions.map { var s = $0; s.title = AIMonitor.safeTitle($0.title); return s })
        }
        pending = (named, gap, stats)
        return (AIMonitor.tidy(grouped), system, gpu, stats)
    }

    /// Makes the grouped list easier to read without changing any totals.
    static func tidy(_ tools: [AIToolUsage]) -> [AIToolUsage] { retitle(fold(tools)) }

    /// Folds an app's stray one-process scraps (crash reporters, detached helpers, small system
    /// services) into its main session. A real command-line session is never folded, however small:
    /// it is its own piece of work.
    static func fold(_ tools: [AIToolUsage]) -> [AIToolUsage] {
        tools.map { usage in
            var sessions = usage.sessions
            guard sessions.count > 1, let mainID = sessions.max(by: { $0.memoryBytes < $1.memoryBytes })?.id else { return usage }
            func isScrap(_ s: AISession) -> Bool {
                guard s.id != mainID, s.processes.count == 1, s.memoryBytes < 64 << 20, let name = s.processes.first?.name.lowercased() else { return false }
                return usage.tool.id == "apple-intelligence" || name.contains("helper") || name.contains("crashpad") || name.contains("native-host")
            }
            let scraps = sessions.filter(isScrap)
            guard !scraps.isEmpty, let main = sessions.firstIndex(where: { $0.id == mainID }) else { return usage }
            sessions[main].processes += scraps.flatMap(\.processes)
            sessions.removeAll(where: isScrap)
            return AIToolUsage(tool: usage.tool, sessions: sessions)
        }
    }

    /// A title is shown in notifications and written to the log, so it must be a short name and
    /// never free text from a command line. Anything doubtful is dropped here as a second check.
    static func safeTitle(_ title: String) -> String {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let words = t.split(whereSeparator: { $0 == " " || $0 == "\t" }).count
        if t.isEmpty || t.count > 40 || t.hasPrefix("-") || t.contains("\n") || t.contains("/") || words > 3 { return "" }
        return t
    }

    /// Gives every session of a tool a distinct, readable name.
    static func retitle(_ tools: [AIToolUsage]) -> [AIToolUsage] {
        let clock = DateFormatter()
        clock.dateFormat = "h:mm a"
        return tools.map { usage in
            var sessions = usage.sessions
            for i in sessions.indices { sessions[i].title = safeTitle(sessions[i].title) }
            let generic = { (s: AISession) in s.title.isEmpty || s.title.hasPrefix("Session ") }
            if sessions.count == 1, generic(sessions[0]) {
                sessions[0].title = sessions[0].processes.count > 1 ? "App and helpers" : "App"
                return AIToolUsage(tool: usage.tool, sessions: sessions)
            }
            var seen: [String: Int] = [:]
            for s in sessions { seen[generic(s) ? "" : s.title, default: 0] += 1 }
            for i in sessions.indices {
                let started = "started \(clock.string(from: sessions[i].startTime))"
                if generic(sessions[i]) {
                    sessions[i].title = started.prefix(1).uppercased() + started.dropFirst()
                } else if seen[sessions[i].title, default: 0] > 1 {
                    sessions[i].title += ", \(started)"
                }
            }
            // Two sessions begun in the same minute still collide: number them, oldest first.
            var count: [String: Int] = [:]
            for s in sessions { count[s.title, default: 0] += 1 }
            var next: [String: Int] = [:]
            for i in sessions.indices.sorted(by: { (sessions[$0].startTime, sessions[$0].rootPid) < (sessions[$1].startTime, sessions[$1].rootPid) })
            where count[sessions[i].title, default: 0] > 1 {
                let base = sessions[i].title
                next[base, default: 0] += 1
                if next[base]! > 1 { sessions[i].title = "\(base) (\(next[base]!))" }
            }
            return AIToolUsage(tool: usage.tool, sessions: sessions)
        }
    }

    static func summarize(_ tools: [AIToolUsage], system: SystemSnapshot, at time: Date = Date()) -> AIStats {
        var s = AIStats()
        s.sampledAt = time
        let gb = 1_073_741_824.0
        s.pressure = system.memoryPressure
        s.swapGB = Double(system.swapUsedBytes) / gb
        for t in tools {
            s.totalCPU += t.cpuPercent
            s.totalMemoryGB += Double(t.memoryBytes) / gb
            s.totalPowerW += t.powerW
            s.totalGPU += t.gpuShare
        }
        s.totalGPU = min(1, s.totalGPU)
        s.hasEnergy = s.totalPowerW > 0.01
        let sessions = tools.flatMap(\.sessions)
        func label(_ x: AISession) -> String { x.title.isEmpty ? x.tool.name : "\(x.tool.name) (\(x.title))" }
        if let m = sessions.max(by: { $0.memoryBytes < $1.memoryBytes }) {
            s.topMemorySession = .init(label: label(m), value: Double(m.memoryBytes) / gb)
        }
        if s.hasEnergy, let p = sessions.max(by: { $0.powerW < $1.powerW }) {
            s.topPowerSession = .init(label: label(p), value: p.powerW)
        } else if let p = sessions.max(by: { $0.cpuPercent < $1.cpuPercent }), p.cpuPercent >= 20 {
            s.topPowerSession = .init(label: label(p), value: p.cpuPercent)
        }
        var best: (ProcSample, AISession)?
        for x in sessions { for p in x.processes where p.cpuPercent > (best?.0.cpuPercent ?? 0) { best = (p, x) } }
        if let (p, x) = best { s.topCPUProcess = .init(label: "\(p.name) in \(label(x))", value: p.cpuPercent) }
        for x in sessions {
            let g = Double(x.memoryBytes) / gb
            if g >= 1 { s.sessions.append(.init(id: x.id, label: label(x), value: g)) }
            for p in x.processes where p.cpuPercent >= 50 {
                s.busyProcesses.append(.init(id: "\(p.pid)-\(Int(p.startTime.timeIntervalSince1970))", label: "\(p.name) in \(label(x))", value: p.cpuPercent))
            }
        }
        return s
    }
}

import Foundation
import Combine
import AppKit

/// Samples the power sensors on a timer, keeps a short history, and runs the alert rules.
final class Monitor: ObservableObject {
    let settings: Settings
    let reader = PowerReader()
    let engine = AlertEngine()
    let ai = AIMonitor()
    let archive: HistoryStore
    let claude = ClaudeActivityStore()
    /// The AI pass is the costly one, so it runs slower while nobody is looking.
    var panelOpen = false
    @Published private(set) var historyRevision = 0
    private var lastPowerUptime = 0.0
    var alerter: Alerter?
    var onTick: (() -> Void)?

    @Published private(set) var latest = Sample()
    @Published private(set) var history: [Sample] = []
    @Published private(set) var active: [ActiveAlert] = []
    @Published private(set) var silenced: Set<RuleID> = []
    @Published private(set) var snoozeUntil: Date?
    @Published private(set) var drillUntil: Date?

    private var timer: Timer?
    private var bag = Set<AnyCancellable>()

    init(settings: Settings, historyDirectory: URL = HistoryLocation.directory) {
        self.settings = settings
        archive = HistoryStore(directory: historyDirectory)
        settings.$data.map(\.refreshInterval).removeDuplicates()
            .sink { [weak self] in self?.schedule(interval: $0) }.store(in: &bag)
        ai.onSample = { [weak self] tools, interval, stats, time in
            guard let self else { return }
            self.archive.record(tools: tools, interval: interval, at: time)
            self.archive.recordEverything(cpuPercent: stats.allCPU, processPowerW: stats.allPowerW, interval: interval, at: time)
            if self.panelOpen { self.historyRevision &+= 1 }
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.tick()
        }
    }

    var isSnoozed: Bool { snoozeUntil.map { $0 > Date() } ?? false }

    /// Alarm-level alerts that should currently make noise.
    var soundingAlarms: [ActiveAlert] {
        isSnoozed ? [] : active.filter { $0.level == .alarm && !silenced.contains($0.rule) }
    }
    var hasAlarm: Bool { active.contains { $0.level == .alarm } }

    func start() { tick() }

    private func schedule(interval: Double) {
        timer?.invalidate()
        let t = Timer(timeInterval: max(0.25, interval), repeats: true) { [weak self] _ in self?.tick() }
        t.tolerance = 0.02
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func tick() {
        var s = reader.read()
        if let until = drillUntil {
            if until > Date() { applyDrill(&s) } else { drillUntil = nil }
        }
        latest = s
        history.append(s)
        let cutoff = s.time.addingTimeInterval(-settings.data.historyMinutes * 60)
        if let firstKeep = history.firstIndex(where: { $0.time >= cutoff }), firstKeep > 0 {
            history.removeFirst(firstKeep)
        }
        if let u = snoozeUntil, u <= Date() { snoozeUntil = nil }

        ai.refreshIfDue(interval: panelOpen ? settings.data.aiInterval : max(settings.data.aiInterval, 5), historyMinutes: settings.data.historyMinutes)
        let up = ProcessInfo.processInfo.systemUptime
        if !s.simulated, lastPowerUptime > 0 {
            archive.recordPower(inputW: s.inputW, systemW: s.systemW, batteryW: s.batteryW, onAC: s.onAC, hasBattery: s.hasBattery,
                                interval: up - lastPowerUptime, at: s.time)
        }
        lastPowerUptime = up
        claude.refreshIfDue(enabled: settings.data.countClaudeActivity && !s.simulated, now: s.time)
        alerter?.sendWeeklySummaryIfDue(archive: archive, now: s.time)
        archive.flushIfDue(now: s.time, every: 300)   // the whole file is rewritten each time, so not too often
        let events = engine.evaluate(s, ai: ai.stats, settings: settings.data)
        for case .resolved(let id) in events { silenced.remove(id) }
        for case .fired(let a) in events where a.level == .alarm && !s.simulated { archive.recordAlarm(at: s.time) }
        let now = engine.active
        if now != active { active = now }
        alerter?.handle(events)
        onTick?()
    }

    private func applyDrill(_ s: inout Sample) {
        s.simulated = true
        s.onAC = true
        if s.ratedW <= 0 { s.ratedW = 140; s.adapterName = "Drill adapter" }
        s.inputW = s.ratedW
        s.systemW = s.ratedW + 22
        s.batteryW = -25
        // With the battery buffer on, the drill pretends the charge has reached the floor, so the alarm still sounds.
        if settings.data.inBuffer(s.percent) { s.percent = settings.data.bufferFloor }
        s.inputV = 28; s.inputA = s.ratedW / 28
        s.contractW = s.ratedW; s.contractV = 28
    }

    /// Pretends the adapter is overwhelmed so the alarm path can be checked end to end.
    func runDrill(seconds: Double = 25) {
        EventLog.write("DRILL started (\(Int(seconds)) s of simulated drain)")
        silenced.removeAll(); snoozeUntil = nil
        drillUntil = Date().addingTimeInterval(seconds)
        tick()
    }

    func resetHistory() {
        archive.reset(now: Date())
        archive.flush()
        EventLog.write("HISTORY reset")
        historyRevision &+= 1
    }

    func silenceAll() {
        silenced.formUnion(active.map(\.rule))
        alerter?.refresh(); onTick?()
    }

    func silence(_ id: RuleID) {
        silenced.insert(id)
        alerter?.refresh(); onTick?()
    }

    func snooze(minutes: Double) {
        snoozeUntil = minutes > 0 ? Date().addingTimeInterval(minutes * 60) : nil
        EventLog.write(minutes > 0 ? "SNOOZE \(Int(minutes)) min" : "SNOOZE ended")
        alerter?.refresh(); onTick?()
    }

    // Window statistics for the dashboard.
    var peakInputW: Double { history.map(\.inputW).max() ?? 0 }
    var avgInputW: Double {
        let on = history.filter(\.onAC)
        return on.isEmpty ? 0 : on.map(\.inputW).reduce(0, +) / Double(on.count)
    }
}

enum HistoryLocation {
    /// ~/Library/Application Support/AI Watch
    static let directory: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("AI Watch", isDirectory: true)
    }()
}

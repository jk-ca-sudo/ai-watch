import Foundation

/// The main thread owns the store and makes every call, including saves.
final class HistoryStore {
    private struct Archive: Codable {
        var version: Int? = 1
        var since: Date
        var days: [String: DayRecord]
    }

    private let file: URL
    private let calendar: Calendar
    private let formatter: DateFormatter
    private var cachedDay: (bounds: DateInterval, key: String)?
    private var records: [String: DayRecord] = [:]
    private var pendingChange: Date?
    private var lastWrite: Date?
    private var canWrite = true
    private(set) var since: Date

    convenience init(directory: URL, calendar: Calendar = .current) {
        self.init(directory: directory, calendar: calendar, now: Date())
    }

    fileprivate init(directory: URL, calendar: Calendar, now: Date) {
        self.calendar = calendar
        formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        file = directory.appendingPathComponent("history.json")
        since = now

        let fm = FileManager.default
        do {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            guard fm.fileExists(atPath: file.path) else {
                pendingChange = now   // Preserve the first launch even if no tools ran.
                return
            }
            let data = try Data(contentsOf: file)
            do {
                let archive = try JSONDecoder().decode(Archive.self, from: data)
                since = archive.since
                records = archive.days
            } catch {
                // Never replace a previous backup, even after two failures in the same second.
                let stamp = String(format: "%.0f", floor(now.timeIntervalSince1970))
                var backup = directory.appendingPathComponent("history-corrupt-\(stamp).json")
                if fm.fileExists(atPath: backup.path) {
                    backup = directory.appendingPathComponent("history-corrupt-\(stamp)-\(UUID().uuidString).json")
                }
                try fm.moveItem(at: file, to: backup)
                pendingChange = now
            }
        } catch {
            // An unreadable file or a failed move must leave the original untouched.
            canWrite = false
            NSLog("AI Watch could not open history: %@", error.localizedDescription)
        }
    }

    private func key(at time: Date) -> String? {
        guard time.timeIntervalSinceReferenceDate.isFinite else { return nil }
        if let day = cachedDay, time >= day.bounds.start, time < day.bounds.end { return day.key }
        guard let bounds = calendar.dateInterval(of: .day, for: time) else { return nil }
        let key = formatter.string(from: time)
        cachedDay = (bounds, key)
        return key
    }

    private func valid(_ interval: TimeInterval) -> Bool {
        interval.isFinite && interval > 0 && interval <= 30
    }

    private func reading(_ value: Double) -> Double {
        value.isFinite && value > 0 ? value : 0
    }

    func record(tools: [AIToolUsage], interval: TimeInterval, at time: Date) {
        guard valid(interval), !tools.isEmpty, let key = key(at: time) else { return }
        // Sum concurrent sessions before taking maxima or counting time. A tool ID
        // may occur more than once, and several sessions can share a project.
        var sample: [String: ToolDay] = [:]
        var memory = 0.0
        for usage in tools where !usage.sessions.isEmpty {
            let tool = usage.tool
            for session in usage.sessions {
                let title = session.title
                let project = title.hasPrefix("Session ") || title.hasPrefix("Started ") ? "" : title
                var part = UsageTotals()
                // Sanitize each process separately. Convert before summing so two
                // large byte counts cannot overflow an unsigned integer.
                for process in session.processes {
                    part.energyWh += reading(process.powerW) * (interval / 3600)
                    part.cpuCoreSeconds += reading(process.cpuPercent) / 100 * interval
                    part.gpuSeconds += reading(process.gpuShare) * interval
                    part.peakMemoryGB += Double(process.memoryBytes) / 1_073_741_824
                }
                part.memoryGBSeconds = part.peakMemoryGB * interval
                memory += part.peakMemoryGB
                addSession(part, project, interval, to: &sample[tool.id, default: ToolDay(name: tool.name, kind: tool.kind.rawValue)])
            }
        }
        guard !sample.isEmpty else { return }
        merge(sample, into: &records[key, default: DayRecord(day: key)].tools)
        if memory > (records[key]?.system.peakAIMemoryGB ?? 0) { records[key]?.system.peakAIMemoryGB = memory }
        pendingChange = time
    }

    private func addSession(_ part: UsageTotals, _ project: String, _ interval: TimeInterval, to tool: inout ToolDay) {
        func accumulate(_ total: inout UsageTotals) {
            total.energyWh += part.energyWh
            total.cpuCoreSeconds += part.cpuCoreSeconds
            total.gpuSeconds += part.gpuSeconds
            total.memoryGBSeconds += part.memoryGBSeconds
            total.peakMemoryGB += part.peakMemoryGB
            total.activeSeconds = interval
        }
        accumulate(&tool.totals)
        accumulate(&tool.projects[project, default: UsageTotals()])
    }

    /// Fold samples into a day, or days (oldest first) into a summary.
    private func merge(_ source: [String: ToolDay], into tools: inout [String: ToolDay]) {
        for (id, tool) in source {
            if tools[id] == nil {
                tools[id] = tool
                continue
            }
            tools[id]?.name = tool.name
            tools[id]?.kind = tool.kind
            tools[id]?.totals.add(tool.totals)
            for (project, totals) in tool.projects {
                tools[id]?.projects[project, default: UsageTotals()].add(totals)
            }
        }
    }

    func recordPower(inputW: Double, systemW: Double, batteryW: Double, onAC: Bool, hasBattery: Bool,
                     interval: TimeInterval, at time: Date) {
        guard valid(interval), let key = key(at: time) else { return }
        let hours = interval / 3600
        var power = SystemDay(sampledSeconds: interval, systemWh: reading(systemW) * hours)
        if onAC {
            power.adapterWh = reading(inputW) * hours
            if hasBattery && batteryW.isFinite && batteryW < 0 {
                power.batteryDrainOnACWh = -batteryW * hours
                power.drainOnACSeconds = interval
            }
        }
        records[key, default: DayRecord(day: key)].system.add(power)
        pendingChange = time
    }

    /// All visible processes, including AI. Only the power sampler counts awake time.
    func recordEverything(cpuPercent: Double, processPowerW: Double, interval: TimeInterval, at time: Date) {
        guard valid(interval), let key = key(at: time) else { return }
        let all = SystemDay(allCpuCoreSeconds: reading(cpuPercent) / 100 * interval,
                            allProcessWh: reading(processPowerW) * (interval / 3600))
        records[key, default: DayRecord(day: key)].system.add(all)
        pendingChange = time
    }

    func recordAlarm(at time: Date) {
        guard let key = key(at: time), records[key]?.system.alarms != Int.max else { return }
        records[key, default: DayRecord(day: key)].system.alarms += 1
        pendingChange = time
    }

    func summary(_ range: HistoryRange, now: Date) -> HistorySummary {
        let count: Int
        switch range {
        case .today: count = 1
        case .week: count = 7
        case .month: count = 30
        case .lifetime: count = 0
        }

        let from: Date
        let keys: [String]
        if range == .lifetime {
            from = since
            keys = records.keys.sorted()
        } else {
            guard now.timeIntervalSinceReferenceDate.isFinite,
                  let first = calendar.date(byAdding: .day, value: 1 - count, to: now) else {
                return HistorySummary(range: range, from: since, dayCount: 0)
            }
            from = calendar.startOfDay(for: first)
            let lower = formatter.string(from: from)
            let upper = formatter.string(from: now)
            keys = records.keys.filter { lower <= $0 && $0 <= upper }.sorted()
        }

        var result = HistorySummary(range: range, from: from, dayCount: keys.count)
        var tools: [String: ToolDay] = [:]
        for key in keys {
            guard let day = records[key] else { continue }
            // A damaged but decodable archive can contain extreme alarm counts.
            var system = day.system
            system.alarms = min(max(0, system.alarms), Int.max - result.system.alarms)
            result.system.add(system)
            merge(day.tools, into: &tools)
        }

        func rank(_ totals: UsageTotals, _ name: String, _ id: String = "") -> (Double, Double, String, String) {
            (-totals.energyWh, -totals.cpuCoreSeconds, name, id)
        }
        result.tools = tools.map { id, tool in
            let projects = tool.projects.map { ProjectSummary(name: $0.key, totals: $0.value) }
                .sorted { rank($0.totals, $0.name) < rank($1.totals, $1.name) }
            return ToolSummary(id: id, name: tool.name, kind: tool.kind, totals: tool.totals, projects: projects)
        }.sorted {
            rank($0.totals, $0.name, $0.id) < rank($1.totals, $1.name, $1.id)
        }
        // Use a stable addition order across JSON round trips. Individual tools'
        // peaks may have happened at different times.
        for tool in result.tools { result.ai.add(tool.totals) }
        result.ai.peakMemoryGB = result.system.peakAIMemoryGB
        return result
    }

    func days(last count: Int, now: Date) -> [DayRecord] {
        guard count > 0, now.timeIntervalSinceReferenceDate.isFinite else { return [] }
        var days: [DayRecord] = []
        var date = now
        for _ in 0..<count {
            let key = formatter.string(from: date)
            days.append(records[key] ?? DayRecord(day: key))
            guard let previous = calendar.date(byAdding: .day, value: -1, to: date), previous < date else { break }
            date = previous
        }
        return days.reversed()
    }

    func reset(now: Date) {
        guard now.timeIntervalSinceReferenceDate.isFinite else { return }
        records.removeAll()
        since = now
        pendingChange = now
        flush()
    }

    func flushIfDue(now: Date, every: TimeInterval = 60) {
        guard pendingChange != nil, now.timeIntervalSinceReferenceDate.isFinite, every.isFinite else { return }
        if let last = lastWrite, now >= last, now.timeIntervalSince(last) < every { return }
        save(at: now)
    }

    func flush() {
        if let time = pendingChange { save(at: time) }
    }

    private func save(at time: Date) {
        guard canWrite else { return }
        do {
            let data = try JSONEncoder().encode(Archive(since: since, days: records))
            try data.write(to: file, options: .atomic)
            lastWrite = time
            pendingChange = nil
        } catch {
            NSLog("AI Watch could not save history: %@", error.localizedDescription)
        }
    }
}

/// Synthetic samples only. Never touches the user's history.
func historyStoreSelfTest() -> Bool {
    var failures = 0
    func check(_ name: String, _ ok: Bool) {
        print((ok ? "PASS  " : "FAIL  ") + name)
        if !ok { failures += 1 }
    }
    func close(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 1e-9 }

    let fm = FileManager.default
    let directory = fm.temporaryDirectory.appendingPathComponent("AIWatch-\(UUID().uuidString)")
    defer { try? fm.removeItem(at: directory) }
    let file = directory.appendingPathComponent("history.json")
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
    func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0, _ second: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: second))!
    }
    let now = date(2026, 3, 10, 12)
    let start = date(2025, 12, 31, 12)
    func load() -> HistoryStore { HistoryStore(directory: directory, calendar: calendar, now: start) }
    let store = load()
    let editor = AITool(id: "e", name: "Editor", kind: .editor)
    let agent = AITool(id: "a", name: "Agent", kind: .codingAgent)
    func session(_ tool: AITool, _ pid: Int32, _ title: String, _ watts: Double, _ cpu: Double,
                 _ gpu: Double, _ gb: UInt64) -> AISession {
        let process = ProcSample(pid: pid, ppid: 1, name: "test", path: "", startTime: start, cpuPercent: cpu,
                                 memoryBytes: gb << 30, powerW: watts, gpuShare: gpu)
        return AISession(id: String(pid), tool: tool, title: title, rootPid: pid, startTime: start, processes: [process])
    }
    let pair = AIToolUsage(tool: editor, sessions: [
        session(editor, 1, "demo", 90, 150, 0.25, 2), session(editor, 2, "demo", 90, 50, 0.125, 3)])
    let single = AIToolUsage(tool: editor, sessions: [session(editor, 1, "demo", 45, 25, 0.125, 1)])
    store.record(tools: [pair], interval: 10, at: now.addingTimeInterval(-20))
    store.record(tools: [single], interval: 20, at: now)
    let first = store.summary(.today, now: now)
    let usage = first.ai
    check("AI watt-hours, core-seconds and GPU-seconds",
          close(usage.energyWh, 0.75) && usage.cpuCoreSeconds == 25 && usage.gpuSeconds == 6.25)
    check("concurrent memory sums before taking the peak", usage.memoryGBSeconds == 70 && usage.peakMemoryGB == 5)
    check("shared project counts active time once per tool and project",
          usage.activeSeconds == 30 && first.tools.first?.projects == [ProjectSummary(name: "demo", totals: usage)])

    let placeholders = AIToolUsage(tool: agent, sessions: [
        session(agent, 3, "", 1, 0, 0, 1), session(agent, 4, "Session 2", 2, 0, 0, 2),
        session(agent, 5, "Started 11:00", 3, 0, 0, 3)])
    store.record(tools: [single, placeholders], interval: 2, at: now)
    let combined = store.summary(.today, now: now)
    let unknown = combined.tools.last?.projects
    check("empty and placeholder names share one unnamed project",
          unknown?.count == 1 && unknown?.first?.name == "" && unknown?.first?.totals.peakMemoryGB == 6 &&
          unknown?.first?.totals.activeSeconds == 2)
    check("whole-Mac peak uses simultaneous memory", combined.system.peakAIMemoryGB == 7 && combined.ai.peakMemoryGB == 7)

    func power(_ input: Double, _ system: Double, _ battery: Double, ac: Bool = true, laptop: Bool = true,
               seconds: Double = 30) {
        store.recordPower(inputW: input, systemW: system, batteryW: battery, onAC: ac, hasBattery: laptop,
                          interval: seconds, at: now)
    }
    power(60, 90, -30)
    power(60, 60, -30, laptop: false)
    power(60, 30, -30, ac: false)
    power(60, 30, 30)
    let powerDay = store.summary(.today, now: now).system
    check("adapter excludes time on battery and system includes all samples",
          powerDay.sampledSeconds == 120 && close(powerDay.adapterWh, 1.5) && close(powerDay.systemWh, 1.75))
    check("only a discharging laptop on AC counts as adapter drain",
          close(powerDay.batteryDrainOnACWh, 0.25) && powerDay.drainOnACSeconds == 30)

    store.recordEverything(cpuPercent: 250, processPowerW: 90, interval: 20, at: now)
    store.recordEverything(cpuPercent: 100, processPowerW: 180, interval: 10, at: now)
    let before = store.summary(.lifetime, now: now)
    check("all-process CPU and energy leave AI and awake time unchanged",
          before.system.allCpuCoreSeconds == 60 && before.system.allProcessWh == 1 &&
          before.ai == combined.ai && before.system.sampledSeconds == powerDay.sampledSeconds)
    for bad in [0, -1, Double.nan, .infinity, 30.01, 3600] {
        store.record(tools: [pair], interval: bad, at: now)
        power(60, 90, -30, seconds: bad)
        store.recordEverything(cpuPercent: 250, processPowerW: 90, interval: bad, at: now)
    }
    check("invalid intervals are ignored by all samplers", store.summary(.lifetime, now: now) == before)
    power(.nan, -5, -.infinity)
    power(-1, .nan, .nan)
    let invalid = AIToolUsage(tool: editor, sessions: [
        session(editor, 6, "bad", .nan, -1, .nan, 0), session(editor, 7, "bad", -1, .infinity, -2, 0)])
    store.record(tools: [invalid], interval: 1, at: now)
    let after = store.summary(.today, now: now)
    check("bad wattage, CPU and GPU readings contribute zero",
          after.ai.energyWh == before.ai.energyWh && after.ai.cpuCoreSeconds == before.ai.cpuCoreSeconds &&
          after.ai.gpuSeconds == before.ai.gpuSeconds && after.system.systemWh == powerDay.systemWh &&
          after.system.adapterWh == powerDay.adapterWh && after.system.drainOnACSeconds == 30)

    store.record(tools: [pair], interval: 2, at: date(2025, 12, 31, 23, 59, 59))
    store.record(tools: [single], interval: 3, at: date(2026, 1, 1, 0, 0, 1))
    let turn = store.days(last: 3, now: date(2026, 1, 2))
    check("midnight at New Year assigns each whole sample to its ending day",
          turn.map(\.day) == ["2025-12-31", "2026-01-01", "2026-01-02"] &&
          turn.map { $0.aiTotals.activeSeconds } == [2, 3, 0])
    let old = AITool(id: "e", name: "Old Editor", kind: .localModel)
    store.record(tools: [AIToolUsage(tool: old, sessions: [session(old, 8, "old", 1, 0, 0, 1)])],
                 interval: 1, at: date(2026, 3, 8, 1, 59, 59))
    store.recordAlarm(at: date(2026, 3, 8, 23, 59, 59))
    store.recordAlarm(at: date(2026, 3, 9, 0, 0, 1))
    let spring = store.days(last: 4, now: date(2026, 3, 9))
    check("chart includes empty days oldest first", spring.map(\.day) == ["2026-03-06", "2026-03-07", "2026-03-08", "2026-03-09"] &&
          spring.first == DayRecord(day: "2026-03-06") && store.days(last: 0, now: now).isEmpty)
    check("23-hour daylight-saving day ends at local midnight",
          spring.map { $0.system.alarms } == [0, 0, 1, 1] && spring.map { $0.aiTotals.activeSeconds } == [0, 0, 1, 0])
    let latest = store.summary(.lifetime, now: now).tools.first
    check("backward clock keeps later records and most recent tool metadata",
          latest?.name == editor.name && latest?.kind == editor.kind.rawValue && latest?.totals.activeSeconds == 39)

    do {
        store.flushIfDue(now: now)
        let reloaded = load()
        check("save and reload preserve every summary", HistoryRange.allCases.allSatisfy {
            store.summary($0, now: now) == reloaded.summary($0, now: now)
        })
        // Set a known old timestamp so this works even on coarse file systems.
        try fm.setAttributes([.modificationDate: start], ofItemAtPath: file.path)
        func modified() throws -> Date? { try fm.attributesOfItem(atPath: file.path)[.modificationDate] as? Date }
        store.flushIfDue(now: now.addingTimeInterval(120))
        check("a clean store leaves the modification date alone", try modified() == start)
        store.recordAlarm(at: now.addingTimeInterval(1))
        store.flushIfDue(now: now.addingTimeInterval(59))
        check("pending changes wait for the write interval", try modified() == start)
        store.flushIfDue(now: now.addingTimeInterval(60))
        check("pending changes save when due", load().summary(.today, now: now).system.alarms == 1)

        let resetDate = date(2026, 2, 1, 9)
        store.reset(now: resetDate)
        let cleared = load()
        check("reset clears disk and memory and moves the start date",
              store.since == resetDate && cleared.since == resetDate &&
              store.summary(.lifetime, now: now).dayCount == 0 && cleared.summary(.lifetime, now: now).dayCount == 0)
        // Distinct counts reveal whether either side of each cutoff was misplaced.
        for (offset, alarms) in [(0, 1), (6, 2), (7, 4), (29, 8), (30, 16)] {
            let when = calendar.date(byAdding: .day, value: -offset, to: now)!
            for _ in 0..<alarms { store.recordAlarm(at: when) }
        }
        func includes(_ range: HistoryRange, _ from: Date, _ days: Int, _ alarms: Int) -> Bool {
            let s = store.summary(range, now: now)
            return s.from == from && s.dayCount == days && s.system.alarms == alarms
        }
        check("today counts just today", includes(.today, date(2026, 3, 10), 1, 1))
        check("week includes day 6 and excludes day 7", includes(.week, date(2026, 3, 4), 2, 3))
        check("month includes day 29 and excludes day 30", includes(.month, date(2026, 2, 9), 4, 15))
        check("lifetime starts at reset and includes day 30", includes(.lifetime, resetDate, 5, 31))
        store.flush()
        var json = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any] ?? [:]
        json["futureField"] = [1, 2, 3]
        try JSONSerialization.data(withJSONObject: json).write(to: file, options: .atomic)
        check("unknown archive fields are ignored", load().summary(.lifetime, now: now) == store.summary(.lifetime, now: now))

        // Make both levels sort on each tie breaker, with repeated tool IDs.
        var ranked: [AIToolUsage] = []
        for (name, watts, cpu) in [("Beta", 1.0, 5.0), ("Alpha", 1, 5), ("Core", 1, 10), ("Power", 2, 0)] {
            let tool = AITool(id: name, name: name, kind: .editor)
            ranked.append(AIToolUsage(tool: tool, sessions: [session(tool, 9, name, watts, cpu, 0, 1)]))
            ranked.append(AIToolUsage(tool: editor, sessions: [session(editor, 10, name, watts, cpu, 0, 1)]))
        }
        store.record(tools: ranked, interval: 1, at: now)
        let sorted = store.summary(.today, now: now).tools
        let order = ["Power", "Core", "Alpha", "Beta"]
        check("tools and projects sort by energy, CPU and name",
              sorted.map(\.name) == ["Editor"] + order && sorted.first?.projects.map(\.name) == order)
        check("repeated tool IDs count one interval", sorted.first?.totals.activeSeconds == 1 &&
              sorted.first?.totals.peakMemoryGB == 4)

        let broken = Data("{incomplete".utf8)
        try broken.write(to: file, options: .atomic)
        let fresh = load()
        fresh.flush()
        let backup = directory.appendingPathComponent("history-corrupt-\(Int(start.timeIntervalSince1970)).json")
        check("corrupt history is preserved byte for byte", try Data(contentsOf: backup) == broken)
        check("recovery starts a fresh empty record", fresh.since == start && fresh.summary(.lifetime, now: now).dayCount == 0 &&
              load().summary(.lifetime, now: now).dayCount == 0)
    } catch {
        check("history file operations (\(error))", false)
    }
    return failures == 0
}

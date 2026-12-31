import Foundation

/// Drives the alert rules with made-up readings and checks what fires. Run with `--selftest`.
func runSelfTest() -> Bool {
    var failures = 0
    func check(_ name: String, _ ok: Bool) {
        print((ok ? "PASS  " : "FAIL  ") + name)
        if !ok { failures += 1 }
    }
    let cfg = SettingsData()
    let t0 = Date(timeIntervalSince1970: 1_000_000)
    func sample(_ dt: Double, ac: Bool = true, input: Double = 80, load: Double = 60, batt: Double = 10,
                pct: Double = 90, rated: Double = 140, temp: Double = 30) -> Sample {
        var s = Sample()
        s.time = t0.addingTimeInterval(dt); s.onAC = ac; s.inputW = input; s.systemW = load; s.batteryW = batt
        s.percent = pct; s.ratedW = rated; s.tempC = temp
        return s
    }
    func fired(_ ev: [AlertEvent]) -> [RuleID] { ev.compactMap { if case .fired(let a) = $0 { return a.rule }; return nil } }
    func resolved(_ ev: [AlertEvent]) -> [RuleID] { ev.compactMap { if case .resolved(let r) = $0 { return r }; return nil } }

    // 1. Healthy: nothing fires.
    var e = AlertEngine()
    var all: [AlertEvent] = []
    for i in 0..<30 { all += e.evaluate(sample(Double(i)), settings: cfg) }
    check("healthy adapter raises nothing", all.isEmpty)

    // 2. Drain on AC fires after the 5 s hold, not before, as an alarm; clears after recovery.
    e = AlertEngine(); all = []
    for i in 0..<5 { all += e.evaluate(sample(Double(i), input: 140, load: 165, batt: -25), settings: cfg) }
    check("drain does not fire before the hold time", !fired(all).contains(.drainOnAC))
    all += e.evaluate(sample(5, input: 140, load: 165, batt: -25), settings: cfg)
    check("drain fires at the hold time", fired(all).contains(.drainOnAC))
    check("drain is an alarm", e.active.first { $0.rule == .drainOnAC }?.level == .alarm)
    check("adapter near limit does not fire before its 10 s hold", !fired(all).contains(.adapterNearMax))
    var later: [AlertEvent] = []
    for i in 6..<20 { later += e.evaluate(sample(Double(i)), settings: cfg) }
    check("drain clears after recovery", resolved(later).contains(.drainOnAC) && e.active.isEmpty)

    // 3. A one-second dip is ignored.
    e = AlertEngine(); all = []
    for i in 0..<20 { all += e.evaluate(sample(Double(i), batt: i == 7 ? -30 : 5), settings: cfg) }
    check("brief dip is ignored", all.isEmpty)

    // 4. Small discharge under the threshold is ignored.
    e = AlertEngine(); all = []
    for i in 0..<20 { all += e.evaluate(sample(Double(i), batt: -1), settings: cfg) }
    check("discharge under the threshold is ignored", !fired(all).contains(.drainOnAC))

    // 5. Battery percentage sliding on AC.
    e = AlertEngine(); all = []
    for i in 0..<10 { all += e.evaluate(sample(Double(i), batt: -1, pct: 90 - Double(i) * 0.5), settings: cfg) }
    check("falling charge on adapter fires", fired(all).contains(.batteryFallingOnAC))

    // 5b. Battery buffer: both drain alerts stay quiet above the floor and work at or below it.
    var buf = SettingsData(); buf.bufferEnabled = true; buf.bufferFloor = 80
    e = AlertEngine(); all = []
    for i in 0..<60 { all += e.evaluate(sample(Double(i), input: 140, load: 165, batt: -25, pct: 100 - Double(i) * 0.3), settings: buf) }
    check("buffer: no drain alert from 100% down to 82%", !fired(all).contains(.drainOnAC) && !fired(all).contains(.batteryFallingOnAC))
    for i in 60..<63 { all += e.evaluate(sample(Double(i), input: 140, load: 165, batt: -25, pct: 81), settings: buf) }
    check("buffer: still quiet at 81%", fired(all).filter { $0 == .drainOnAC || $0 == .batteryFallingOnAC }.isEmpty)
    all = []
    all += e.evaluate(sample(63, input: 140, load: 165, batt: -25, pct: 80), settings: buf)
    check("buffer: falling-charge alert fires on reaching 80%", fired(all).contains(.batteryFallingOnAC))
    check("buffer: watt drain alert waits for its own delay at 80%", !fired(all).contains(.drainOnAC))
    for i in 64..<70 { all += e.evaluate(sample(Double(i), input: 140, load: 165, batt: -25, pct: 80), settings: buf) }
    check("buffer: watt drain alert fires at 80% after its delay", fired(all).contains(.drainOnAC))
    var back: [AlertEvent] = []
    for i in 70..<80 { back += e.evaluate(sample(Double(i), batt: 20, pct: 81), settings: buf) }
    check("buffer: both clear once the charge is back above the floor", resolved(back).contains(.drainOnAC) && resolved(back).contains(.batteryFallingOnAC) && e.active.isEmpty)
    e = AlertEngine(); all = []
    for i in 0..<20 { all += e.evaluate(sample(Double(i), input: 140, load: 165, batt: -25, pct: 70), settings: buf) }
    check("buffer: a drain that starts below the floor alarms as before", fired(all).contains(.drainOnAC))
    check("buffer: off by default", !SettingsData().bufferEnabled && !SettingsData().inBuffer(100))
    let old = (try? JSONDecoder().decode(SettingsData.self, from: Data("{\"refreshInterval\":1}".utf8))) ?? buf
    check("buffer: settings saved by 1.0.0 load with the buffer off", !old.bufferEnabled && old.bufferFloor == 80)

    // 5d. The battery charge in the menu bar.
    var pct = SettingsData()
    check("percent: off by default", pct.batteryPercentText(percent: 79.4, hasBattery: true) == nil)
    pct.showBatteryPercent = true
    check("percent: shown rounded", pct.batteryPercentText(percent: 79.4, hasBattery: true) == "79%")
    check("percent: never on a Mac with no battery", pct.batteryPercentText(percent: 0, hasBattery: false) == nil)
    check("percent: settings saved by an older version load with it off",
          !((try? JSONDecoder().decode(SettingsData.self, from: Data("{}".utf8)))?.showBatteryPercent ?? true))

    // 5c. Load is worked out from the same second's adapter and battery readings.
    #if arch(arm64)
    check("load: adapter in less battery charging", PowerReader.alignedLoad(reported: 40, inputW: 100, batteryW: 30, hasBattery: true) == 70)
    check("load: adapter in plus battery draining", PowerReader.alignedLoad(reported: 40, inputW: 87, batteryW: -25, hasBattery: true) == 112)
    check("load: on battery alone", PowerReader.alignedLoad(reported: 40, inputW: 0, batteryW: -33, hasBattery: true) == 33)
    #endif
    check("load: a desktop keeps the reported figure", PowerReader.alignedLoad(reported: 40, inputW: 0, batteryW: 0, hasBattery: false) == 40)

    // 6. Weak adapter.
    e = AlertEngine(); all = []
    var weak = SettingsData()   // an explicit limit: the default depends on the Mac running the test
    weak.rules[RuleID.weakAdapter.rawValue] = RuleConfig(enabled: true, threshold: 130, holdSeconds: 20, level: .notify)
    for i in 0..<25 { all += e.evaluate(sample(Double(i), input: 50, load: 40, rated: 60), settings: weak) }
    check("underpowered adapter fires", fired(all).contains(.weakAdapter))

    // 7. Unplug: silent when starting on battery, fires on a real disconnect.
    e = AlertEngine(); all = []
    for i in 0..<6 { all += e.evaluate(sample(Double(i), ac: false, input: 0, batt: -30, rated: 0), settings: cfg) }
    check("starting on battery is not announced", !fired(all).contains(.unplugged))
    e = AlertEngine(); all = []
    for i in 0..<5 { all += e.evaluate(sample(Double(i)), settings: cfg) }
    for i in 5..<10 { all += e.evaluate(sample(Double(i), ac: false, input: 0, batt: -30, rated: 0), settings: cfg) }
    check("pulling the adapter fires", fired(all).contains(.unplugged))
    check("no drain alarm when simply on battery", !fired(all).contains(.drainOnAC))

    // 8. Disabled rule stays quiet; custom threshold is honored.
    var custom = SettingsData()
    custom.rules[RuleID.drainOnAC.rawValue] = RuleConfig(enabled: false, threshold: 2, holdSeconds: 5, level: .alarm)
    e = AlertEngine(); all = []
    for i in 0..<20 { all += e.evaluate(sample(Double(i), batt: -25), settings: custom) }
    check("disabled rule stays quiet", !fired(all).contains(.drainOnAC))
    custom.rules[RuleID.drainOnAC.rawValue] = RuleConfig(enabled: true, threshold: 30, holdSeconds: 0, level: .notify)
    e = AlertEngine(); all = []
    for i in 0..<5 { all += e.evaluate(sample(Double(i), batt: -25), settings: custom) }
    check("custom threshold is honored (25 W under a 30 W trigger)", !fired(all).contains(.drainOnAC))
    all += e.evaluate(sample(6, batt: -31), settings: custom)
    check("custom threshold and zero hold fire at once", fired(all).contains(.drainOnAC))

    // 9. Low battery and hot battery.
    e = AlertEngine(); all = []
    for i in 0..<40 { all += e.evaluate(sample(Double(i), ac: false, input: 0, batt: -20, pct: 15, rated: 0, temp: 50), settings: cfg) }
    check("low battery fires", fired(all).contains(.lowBattery))
    check("hot battery fires", fired(all).contains(.hotBattery))

    // AI rules, driven with made-up figures.
    func aiStats(_ dt: Double, mem: Double = 4, top: Double = 2, cpu: Double = 50, worker: String = "100-1",
                 pressure: MemoryPressure = .normal, swap: Double = 0) -> AIStats {
        var a = AIStats()
        a.sampledAt = t0.addingTimeInterval(dt)
        a.totalMemoryGB = mem; a.swapGB = swap; a.pressure = pressure
        a.topMemorySession = .init(label: "Claude Code (demo)", value: top)
        a.sessions = [.init(id: "s1", label: "Claude Code (demo)", value: top)]
        a.busyProcesses = [.init(id: worker, label: "python in Claude Code (demo)", value: cpu)]
        a.topPowerSession = .init(label: "Claude Code (demo)", value: 40); a.hasEnergy = true; a.totalPowerW = 45
        return a
    }
    var aiCfg = SettingsData()
    aiCfg.rules[RuleID.aiMemory.rawValue] = RuleConfig(enabled: true, threshold: 32, holdSeconds: 5, level: .notify)
    aiCfg.rules[RuleID.sessionMemory.rawValue] = RuleConfig(enabled: true, threshold: 16, holdSeconds: 5, level: .notify)
    aiCfg.rules[RuleID.runawayProcess.rawValue] = RuleConfig(enabled: true, threshold: 300, holdSeconds: 10, level: .notify)
    aiCfg.rules[RuleID.swapUse.rawValue] = RuleConfig(enabled: true, threshold: 8, holdSeconds: 5, level: .notify)
    e = AlertEngine(); all = []
    for i in 0..<30 { all += e.evaluate(sample(Double(i)), ai: aiStats(Double(i)), settings: aiCfg) }
    check("quiet AI use raises nothing", all.isEmpty)
    e = AlertEngine(); all = []
    for i in 0..<10 { all += e.evaluate(sample(Double(i)), ai: aiStats(Double(i), mem: 40, top: 20), settings: aiCfg) }
    check("AI memory over its limit fires", fired(all).contains(.aiMemory))
    check("one session over its limit fires", fired(all).contains(.sessionMemory))
    e = AlertEngine(); all = []
    for i in 0..<8 { all += e.evaluate(sample(Double(i)), ai: aiStats(Double(i), cpu: 400), settings: aiCfg) }
    check("a busy process does not fire before its delay", !fired(all).contains(.runawayProcess))
    for i in 8..<14 { all += e.evaluate(sample(Double(i)), ai: aiStats(Double(i), cpu: 400), settings: aiCfg) }
    check("a runaway process fires after its delay", fired(all).contains(.runawayProcess))
    e = AlertEngine(); all = []
    for i in 0..<60 { all += e.evaluate(sample(Double(i)), ai: aiStats(Double(i), cpu: 400, worker: "\(200 + i / 2)-1"), settings: aiCfg) }
    check("a string of short busy workers is not one runaway process", !fired(all).contains(.runawayProcess))
    e = AlertEngine(); all = []
    for i in 0..<20 { all += e.evaluate(sample(Double(i)), ai: aiStats(Double(i), pressure: .warning, swap: 12), settings: aiCfg) }
    check("memory pressure fires", fired(all).contains(.memoryPressure))
    check("swap over its limit fires", fired(all).contains(.swapUse))
    e = AlertEngine(); all = []
    for i in 0..<8 { all += e.evaluate(sample(Double(i), input: 140, load: 165, batt: -25), ai: aiStats(Double(i)), settings: aiCfg) }
    check("the drain alarm names the biggest AI draw", e.active.first { $0.rule == .drainOnAC }?.message.contains("Claude Code (demo)") == true)
    e = AlertEngine(); all = []
    for i in 0..<30 { all += e.evaluate(sample(Double(i)), ai: nil, settings: aiCfg) }
    check("no AI figures yet raises nothing", all.isEmpty)
    e = AlertEngine(); all = []
    for i in 0..<60 { all += e.evaluate(sample(Double(i)), ai: aiStats(-100, mem: 40, top: 20, cpu: 400), settings: aiCfg) }
    check("stale AI figures are ignored", all.isEmpty)
    e = AlertEngine(); all = []
    all += e.evaluate(sample(0), ai: aiStats(0, mem: 40, top: 20, cpu: 400), settings: aiCfg)
    all += e.evaluate(sample(7200), ai: aiStats(7200, mem: 40, top: 20, cpu: 400), settings: aiCfg)
    check("time asleep does not count toward a delay", all.isEmpty)

    // Tidying the grouped list keeps totals and makes names distinct.
    do {
        let tool = AITool(id: "claude-code", name: "Claude Code", kind: .codingAgent)
        func proc(_ pid: Int32, _ mb: UInt64) -> ProcSample {
            ProcSample(pid: pid, ppid: 1, name: "p\(pid)", path: "", startTime: t0.addingTimeInterval(Double(pid) * 60), cpuPercent: 1, memoryBytes: mb << 20)
        }
        func session(_ root: Int32, _ title: String, _ procs: [ProcSample]) -> AISession {
            AISession(id: "\(root)-0", tool: tool, title: title, rootPid: root, startTime: procs[0].startTime, processes: procs)
        }
        let before = AIToolUsage(tool: tool, sessions: [
            session(1, "Claude", [proc(1, 500), proc(2, 100)]), session(3, "Claude", [proc(3, 200)]),
            session(4, "Session 1", [proc(4, 3)]), session(5, "other", [proc(5, 90)])])
        let after = AIMonitor.tidy([before])[0]
        check("tidying keeps every process and the memory total", after.processCount == before.processCount && after.memoryBytes == before.memoryBytes)
        check("a small command-line session is never folded into another", after.sessions.count == 4)
        var helper = proc(9, 3); helper.name = "chrome_crashpad_handler"
        let app = AITool(id: "claude-desktop", name: "Claude", kind: .cloudAssistant)
        let appUsage = AIToolUsage(tool: app, sessions: [
            AISession(id: "7-0", tool: app, title: "Session 1", rootPid: 7, startTime: t0, processes: [proc(7, 700), proc(8, 60)]),
            AISession(id: "9-0", tool: app, title: "Session 2", rootPid: 9, startTime: t0, processes: [helper])])
        let folded = AIMonitor.tidy([appUsage])[0]
        check("an app's stray crash reporter folds into its main session", folded.sessions.count == 1 && folded.processCount == 3 && folded.memoryBytes == appUsage.memoryBytes)
        let twins = AIToolUsage(tool: tool, sessions: [session(21, "Session 1", [proc(21, 80)]), session(21, "Session 2", [proc(21, 70)])])
        check("sessions begun in the same minute still get different names", Set(AIMonitor.tidy([twins])[0].sessions.map(\.title)).count == 2)
        check("free text is never accepted as a session name",
              AIMonitor.safeTitle("review private draft of email") == "" && AIMonitor.safeTitle("--help") == "" && AIMonitor.safeTitle("a/b") == "" && AIMonitor.safeTitle("ai-watch") == "ai-watch")
        check("sessions that share a name are told apart", Set(after.sessions.map(\.title)).count == after.sessions.count)
    }

    // The samplers and the classifier check themselves.
    check("process sampler", processSamplerSelfTest())
    check("graphics sampler", gpuSamplerSelfTest())
    check("system sampler", systemSamplerSelfTest())
    check("AI tool classifier", aiClassifierSelfTest())
    check("history store", historyStoreSelfTest())
    check("claude activity counter", claudeActivitySelfTest())
    #if AIWATCH_PLUS
    check("plus add-on", plusSelfTest())
    #endif

    // Weekly summary: Monday from 9, once a week, and not on a nearly empty record.
    var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "America/Los_Angeles")!
    func at(_ day: Int, _ hour: Int) -> Date { cal.date(from: DateComponents(year: 2027, month: 1, day: day, hour: hour))! }
    check("weekly: due Monday at 9", WeeklySummary.isDue(now: at(4, 9), lastSent: nil, daysRecorded: 7, calendar: cal))
    check("weekly: not before 9", !WeeklySummary.isDue(now: at(4, 8), lastSent: nil, daysRecorded: 7, calendar: cal))
    check("weekly: not on Tuesday", !WeeklySummary.isDue(now: at(5, 10), lastSent: nil, daysRecorded: 7, calendar: cal))
    check("weekly: once per week", !WeeklySummary.isDue(now: at(4, 15), lastSent: WeeklySummary.weekKey(at(4, 9), calendar: cal), daysRecorded: 7, calendar: cal))
    check("weekly: again the next Monday", WeeklySummary.isDue(now: at(11, 9), lastSent: WeeklySummary.weekKey(at(4, 9), calendar: cal), daysRecorded: 7, calendar: cal))
    check("weekly: waits for three days of record", !WeeklySummary.isDue(now: at(4, 9), lastSent: nil, daysRecorded: 2, calendar: cal))
    var wk = HistorySummary(range: .week, from: at(1, 0), dayCount: 7)
    wk.ai.energyWh = 412; wk.ai.cpuCoreSeconds = 3600 * 52; wk.system.systemWh = 1000; wk.system.peakAIMemoryGB = 31.4
    check("weekly: text names energy, share, processor and memory",
          WeeklySummary.text(wk).body == "AI tools used 412 Wh, 41% of this Mac's energy, 52.0 core-h of processor time, a peak of 31.4 GB of memory.")
    let oldSettings = try? JSONDecoder().decode(SettingsData.self, from: Data("{}".utf8))
    check("claude: counting, dollar estimates and weekly summary default on for old settings",
          oldSettings?.countClaudeActivity == true && oldSettings?.showDollarEstimates == true && oldSettings?.weeklySummary == true)

    // 10. Live sensors answer on this Mac.
    let r = PowerReader()
    let s = r.read()
    print("      reading: " + line(s))
    check("live sensors available", r.hasSMC && s.live)
    check("reading is plausible", s.systemW > 1 && s.systemW < 600 && (!s.hasBattery || (s.percent > 0 && s.percent <= 100)))

    // A desktop Mac has no battery: no battery or charger rule may ever fire there.
    e = AlertEngine(); all = []
    for i in 0..<40 {
        var d = sample(Double(i), ac: false, input: 0, batt: -30, pct: 5, rated: 20, temp: 60)
        d.hasBattery = false
        all += e.evaluate(d, settings: cfg)
    }
    check("battery and charger rules stay silent on a desktop Mac", all.isEmpty)

    // Intel fixed-point sensor values decode correctly.
    check("Intel sp78 value decodes", SMC.Value(type: "sp78", data: [0x1A, 0x80]).double == 26.5)
    check("Intel sp96 value decodes", SMC.Value(type: "sp96", data: [0x0A, 0x20]).double == 40.5)

    print(failures == 0 ? "ALL PASSED" : "\(failures) FAILED")
    return failures == 0
}

import SwiftUI

/// Draws the dashboard and the alarm banner to PNG files for a look without opening the app (`--render <folder>`).
@MainActor func renderPreviews(to dir: String) {
    let settings = Settings()
    settings.persist = false
    settings.data = SettingsData()   // show the defaults, not the owner's own choices
    settings.data.rules[RuleID.weakAdapter.rawValue] = RuleConfig(enabled: false, threshold: 130, holdSeconds: 20, level: .notify)
    // A throwaway history, filled with made-up days, and made-up AI tools: public screenshots
    // must not show real project names, and drawing them must not touch the real record.
    let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("aiwatch-render-\(ProcessInfo.processInfo.processIdentifier)")
    defer { try? FileManager.default.removeItem(at: scratch) }
    let monitor = Monitor(settings: settings, historyDirectory: scratch)
    monitor.ai.showDemo()
    monitor.claude.showDemo()
    #if AIWATCH_PLUS
    Plus.shared.loadSavedForPreview()
    #endif
    fillDemoHistory(monitor.archive, tools: monitor.ai.tools)
    // Half a minute of real power readings, so the chart has something to show.
    for _ in 0..<60 { monitor.tick(); RunLoop.main.run(until: Date().addingTimeInterval(0.5)) }
    _ = NSApplication.shared
    func save<V: View>(_ v: V, _ name: String, dark: Bool = false) {
        NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let r = ImageRenderer(content: v.background(Color(nsColor: .windowBackgroundColor)).environment(\.colorScheme, dark ? .dark : .light))
        r.scale = 2
        guard let img = r.nsImage, let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else { print("render failed: \(name)"); return }
        try? png.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name))
        print("wrote \(name)")
    }
    for d in Density.allCases {
        settings.data.density = d
        for tab in Tab.allCases where d == .normal || tab == .now || tab == .alerts {
            settings.data.bufferEnabled = tab == .alerts   // show the buffer card opened up
            save(RootView(monitor: monitor, settings: settings, quit: {}, tab: tab, flat: true), "\(tab.rawValue)-\(d.rawValue).png")
            if d == .normal {
                save(RootView(monitor: monitor, settings: settings, quit: {}, tab: tab, flat: true), "\(tab.rawValue)-\(d.rawValue)-dark.png", dark: true)
            }
        }
    }
    // The readme's opening image and the link preview card.
    settings.data.density = .compact
    save(HeroView(monitor: monitor, settings: settings), "hero.png", dark: true)
    settings.data.density = .normal
    monitor.runDrill(seconds: 60)
    for _ in 0..<26 { monitor.tick(); RunLoop.main.run(until: Date().addingTimeInterval(0.5)) }
    save(RootView(monitor: monitor, settings: settings, quit: {}, tab: .now, flat: true), "now-alarm.png")
    save(RootView(monitor: monitor, settings: settings, quit: {}, tab: .now, flat: true), "now-alarm-dark.png", dark: true)
    save(OverlayView(monitor: monitor), "banner.png")
}

/// Thirty made-up days of use, heavier on weekdays, for screenshots.
func fillDemoHistory(_ store: HistoryStore, tools: [AIToolUsage]) {
    let now = Date()
    for back in (0..<30).reversed() {
        let day = now.addingTimeInterval(-Double(back) * 86400)
        let weekday = Calendar.current.component(.weekday, from: day)
        let busy = (weekday == 1 || weekday == 7) ? 0.25 : 1.0
        let wobble = 0.6 + 0.4 * abs(sin(Double(back) * 1.7))
        let samples = back == 0 ? 180 : Int(900 * busy * wobble)
        // Work starts at nine, or earlier today when the pictures are drawn before then
        // (otherwise "Today" would be empty in a screenshot taken at night).
        let nine = Calendar.current.startOfDay(for: day).addingTimeInterval(9 * 3600)
        let begin = back == 0 ? min(nine, now.addingTimeInterval(-Double(samples) * 30)) : nine
        for i in 0..<samples {
            let t = begin.addingTimeInterval(Double(i) * 30)
            guard t <= now else { break }
            let active = tools.filter { tool in (abs(tool.tool.id.hashValue) &+ i / 40 &+ back) % 3 != 0 || tool.tool.id == "claude-code" }
            store.record(tools: active, interval: 30, at: t)
            let aiW = active.reduce(0) { $0 + $1.powerW }
            let aiCPU = active.reduce(0) { $0 + $1.cpuPercent }
            store.recordEverything(cpuPercent: aiCPU + 140, processPowerW: aiW + 9, interval: 30, at: t)
            let load = aiW + 28
            let drain = load > 92 ? load - 92 : 0
            store.recordPower(inputW: min(load, 92), systemW: load, batteryW: -drain, onAC: true, hasBattery: true, interval: 30, at: t)
        }
        if back % 9 == 3 { store.recordAlarm(at: day) }
    }
}

/// The picture at the top of the readme: the name, one line on what it does, and two real tabs.
struct HeroView: View {
    @ObservedObject var monitor: Monitor
    @ObservedObject var settings: Settings

    private func panel(_ tab: Tab) -> some View {
        RootView(monitor: monitor, settings: settings, quit: {}, tab: tab, flat: true)
            .frame(height: 548, alignment: .top)
            .clipped()
            .background(Color(nsColor: .windowBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.white.opacity(0.14), lineWidth: 1))
            .shadow(color: .black.opacity(0.55), radius: 26, y: 14)
    }

    var body: some View {
        HStack(alignment: .center, spacing: 26) {
            VStack(alignment: .leading, spacing: 14) {
                if let icon = NSImage(contentsOf: Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/AppIcon.icns")) {
                    Image(nsImage: icon).resizable().interpolation(.high).frame(width: 132, height: 132).padding(.leading, -12)
                }
                Text("AI Watch").font(.system(size: 68, weight: .bold)).foregroundStyle(.white)
                Text("See what AI is costing your Mac.")
                    .font(.system(size: 25, weight: .semibold)).foregroundStyle(.white.opacity(0.92))
                    .fixedSize(horizontal: false, vertical: true)
                Text("Processor, memory, graphics and watts for every AI tool and everything it launches. Live, and over time.")
                    .font(.system(size: 17)).foregroundStyle(.white.opacity(0.66)).lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                Text("A free menu bar app for macOS")
                    .font(.system(size: 14, weight: .medium)).foregroundStyle(Color(red: 0.36, green: 0.72, blue: 1))
                    .padding(.top, 4)
            }
            .frame(width: 372, alignment: .leading)
            panel(.ai)
            panel(.history).offset(y: 34)
        }
        .padding(.horizontal, 44)
        .frame(width: 1280, height: 640)
        .background(LinearGradient(colors: [Color(red: 0.05, green: 0.07, blue: 0.14), Color(red: 0.09, green: 0.12, blue: 0.24)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing))
        .clipped()
    }
}

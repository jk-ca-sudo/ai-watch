import Foundation

struct ActiveAlert: Identifiable, Equatable {
    let rule: RuleID
    var level: AlertLevel
    var message: String
    var since: Date
    var id: String { rule.rawValue }
}

enum AlertEvent: Equatable {
    case fired(ActiveAlert)
    case resolved(RuleID)
}

/// Pure decision logic: turns a stream of samples into fired and resolved alerts.
/// No UI, no clock of its own, so it can be tested with synthetic samples.
final class AlertEngine {
    private struct State {
        var conditionSince: Date?
        var clearSince: Date?
        var active: ActiveAlert?
    }
    private var states: [RuleID: State] = [:]
    private var peakPercentOnAC: Double?
    private var first = true
    private var lastEvaluation: Date?
    /// The charge is above the owner's battery buffer floor, so the drain alerts stay quiet.
    private var inBuffer = false
    /// For rules about one process or one session: when each one first went over its limit.
    private var tracks: [RuleID: [String: (since: Date, last: Date)]] = [:]
    /// AI figures older than this are ignored (the sampler stalled, or the Mac just woke).
    var staleAfter: TimeInterval = 30
    /// A condition must stay false this long before an alert clears (stops flapping).
    var clearHold: TimeInterval = 4

    var active: [ActiveAlert] {
        RuleID.allCases.compactMap { states[$0]?.active }
    }

    func reset() { states = [:]; peakPercentOnAC = nil; first = true; tracks = [:]; lastEvaluation = nil }

    func evaluate(_ s: Sample, ai: AIStats? = nil, settings: SettingsData) -> [AlertEvent] {
        let now = s.time
        var events: [AlertEvent] = []

        // A long gap means the Mac slept or the app stalled. Time asleep must not count toward
        // any rule's delay, so every pending countdown starts again.
        if let last = lastEvaluation, now.timeIntervalSince(last) > staleAfter {
            for id in RuleID.allCases { states[id]?.conditionSince = nil }
            tracks = [:]
        }
        lastEvaluation = now
        inBuffer = settings.inBuffer(s.percent)
        let ai = ai.flatMap { abs(now.timeIntervalSince($0.sampledAt)) <= staleAfter ? $0 : nil }

        if s.onAC {
            peakPercentOnAC = max(peakPercentOnAC ?? s.percent, s.percent)
        } else {
            peakPercentOnAC = nil
        }

        for id in RuleID.allCases {
            let cfg = settings.rule(id)
            var st = states[id] ?? State()
            if !cfg.enabled { tracks[id] = nil }
            let (met, message, heldAlready) = cfg.enabled ? condition(id, s, ai, cfg) : (false, "", false)
            let hold = heldAlready ? 0 : cfg.holdSeconds

            if met {
                st.clearSince = nil
                if st.conditionSince == nil { st.conditionSince = now }
                // The Mac may simply have been started on battery: do not announce that as a disconnect.
                if first && id == .unplugged {
                    st.active = ActiveAlert(rule: id, level: cfg.level, message: message, since: now)
                } else if st.active == nil, now.timeIntervalSince(st.conditionSince!) >= hold {
                    let a = ActiveAlert(rule: id, level: cfg.level, message: message, since: now)
                    st.active = a
                    events.append(.fired(a))
                } else if st.active != nil {
                    st.active!.message = message
                    st.active!.level = cfg.level
                }
            } else {
                st.conditionSince = nil
                if st.active != nil {
                    if st.clearSince == nil { st.clearSince = now }
                    if !cfg.enabled || now.timeIntervalSince(st.clearSince!) >= clearHold {
                        st.active = nil
                        st.clearSince = nil
                        events.append(.resolved(id))
                    }
                }
            }
            states[id] = st
        }
        first = false
        return events
    }

    /// The third value is true when the rule has already applied its own delay (the rules that
    /// follow one process or one session), so the general delay must not be applied again.
    private func condition(_ id: RuleID, _ s: Sample, _ ai: AIStats?, _ cfg: RuleConfig) -> (Bool, String, Bool) {
        switch id {
        case .sessionMemory:
            guard let ai else { return (false, "", true) }
            let hit = sustained(id, ai.sessions.filter { $0.value >= cfg.threshold }, now: s.time, hold: cfg.holdSeconds)
            return (hit != nil, hit.map { "\($0.label) is holding \(gb($0.value))." } ?? "", true)
        case .runawayProcess:
            guard let ai else { return (false, "", true) }
            let hit = sustained(id, ai.busyProcesses.filter { $0.value >= cfg.threshold }, now: s.time, hold: cfg.holdSeconds)
            return (hit != nil, hit.map { "\($0.label) has stayed at \(Int($0.value))% processor." } ?? "", true)
        default:
            let (met, message) = simpleCondition(id, s, ai, cfg)
            return (met, message, false)
        }
    }

    /// Follows each item by identity and returns one that has been over the limit for the whole
    /// delay. A different process taking over the top spot each second does not count.
    private func sustained(_ id: RuleID, _ over: [AIStats.Tracked], now: Date, hold: TimeInterval) -> AIStats.Tracked? {
        var seen = tracks[id] ?? [:]
        for item in over {
            if let t = seen[item.id] { seen[item.id] = (t.since, now) } else { seen[item.id] = (now, now) }
        }
        // A short dip under the limit is forgiven; a longer one starts the count again.
        seen = seen.filter { now.timeIntervalSince($0.value.last) <= 10 }
        tracks[id] = seen
        return over.filter { item in seen[item.id].map { now.timeIntervalSince($0.since) >= hold } ?? false }
            .max { $0.value < $1.value }
    }

    private func simpleCondition(_ id: RuleID, _ s: Sample, _ ai: AIStats?, _ cfg: RuleConfig) -> (Bool, String) {
        if !s.hasBattery && RuleInfo.info(id).needsBattery { return (false, "") }
        func w(_ v: Double) -> String { String(format: "%.0f W", v) }
        switch id {
        case .drainOnAC:
            let drain = -s.batteryW
            return (s.onAC && drain >= cfg.threshold && !inBuffer,
                    "Battery is draining \(String(format: "%.1f", drain)) W while plugged in. Adapter gives \(w(s.inputW)), the Mac needs \(w(s.systemW))." + culprit(ai))
        case .batteryFallingOnAC:
            let drop = (peakPercentOnAC ?? s.percent) - s.percent
            return (s.onAC && drop >= cfg.threshold && !inBuffer,
                    "Battery has fallen \(Int(drop)) points to \(Int(s.percent))% while plugged in.")
        case .weakAdapter:
            return (s.onAC && s.ratedW > 0 && s.ratedW < cfg.threshold,
                    "This adapter has offered at most \(w(s.ratedW)), below your \(w(cfg.threshold)) minimum.")
        case .adapterNearMax:
            return (s.onAC && s.ratedW > 0 && s.adapterUse * 100 >= cfg.threshold,
                    "Adapter at \(Int(s.adapterUse * 100))% of its \(w(s.ratedW)) rating (\(w(s.inputW))).")
        case .notCharging:
            return (s.onAC && s.percent < cfg.threshold && s.batteryW < 0.5,
                    "Plugged in at \(Int(s.percent))% but the battery is not charging.")
        case .unplugged:
            return (!s.onAC, "Adapter disconnected. Running on battery at \(Int(s.percent))%.")
        case .lowBattery:
            return (s.percent > 0 && s.percent <= cfg.threshold && s.batteryW < 0.5,
                    "Battery at \(Int(s.percent))%.")
        case .highLoad:
            return (s.systemW >= cfg.threshold, "System load is \(w(s.systemW)).")
        case .hotBattery:
            guard let t = s.tempC else { return (false, "") }
            return (t >= cfg.threshold, "Battery temperature is \(String(format: "%.1f", t)) °C.")
        case .aiMemory:
            guard let ai else { return (false, "") }
            return (ai.totalMemoryGB >= cfg.threshold,
                    "AI tools are holding \(gb(ai.totalMemoryGB))." + (ai.topMemorySession.map { " Largest: \($0.label), \(gb($0.value))." } ?? ""))
        case .sessionMemory, .runawayProcess:
            return (false, "")   // handled in condition(_:), which follows each one by identity
        case .memoryPressure:
            guard let ai else { return (false, "") }
            return (ai.pressure != .normal,
                    "Memory pressure is \(ai.pressure.rawValue). AI tools hold \(gb(ai.totalMemoryGB))." + (ai.topMemorySession.map { " Largest: \($0.label)." } ?? ""))
        case .swapUse:
            guard let ai else { return (false, "") }
            return (ai.swapGB >= cfg.threshold, "\(gb(ai.swapGB)) of memory is swapped to disk.")
        }
    }

    private func gb(_ v: Double) -> String { String(format: v >= 10 ? "%.0f GB" : "%.1f GB", v) }

    /// Names the AI session drawing the most, when there is one worth naming.
    private func culprit(_ ai: AIStats?) -> String {
        guard let ai, let top = ai.topPowerSession else { return "" }
        if ai.hasEnergy { return top.value >= 3 ? " Biggest draw: \(top.label), \(String(format: "%.0f", top.value)) W." : "" }
        return " Busiest: \(top.label), \(Int(top.value))% processor."
    }
}

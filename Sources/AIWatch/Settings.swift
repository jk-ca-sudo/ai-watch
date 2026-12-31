import Foundation
import Combine
import IOKit

enum RuleID: String, CaseIterable, Codable, Identifiable {
    case drainOnAC, batteryFallingOnAC, weakAdapter, adapterNearMax, notCharging, unplugged, lowBattery, highLoad, hotBattery
    case aiMemory, sessionMemory, runawayProcess, memoryPressure, swapUse
    var id: String { rawValue }
}

enum AlertLevel: String, Codable, CaseIterable, Identifiable {
    case notify   // one notification and one sound
    case alarm    // on-screen banner and a repeating alarm until it clears or is silenced
    var id: String { rawValue }
    var label: String { self == .notify ? "Notify" : "Alarm" }
}

struct RuleConfig: Codable, Equatable {
    var enabled: Bool
    var threshold: Double
    var holdSeconds: Double
    var level: AlertLevel
}

/// Static description of a rule: wording, units and the allowed threshold range.
struct RuleInfo {
    let id: RuleID
    let title: String
    let detail: String
    let unit: String
    let range: ClosedRange<Double>
    let step: Double
    let hasThreshold: Bool
    let defaults: RuleConfig
    var group = "Power"

    /// A sensible "too weak" line for this Mac, judged by battery size:
    /// 16-inch MacBook Pro class 130 W, 14-inch class 65 W, MacBook Air class 30 W.
    static let expectedAdapterWatts: Double = {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return 60 }
        defer { IOObjectRelease(service) }
        func number(_ key: String) -> Any? {
            IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
        }
        let top = (number("DesignCapacity") as? NSNumber)?.doubleValue
        let nested = ((number("BatteryData") as? [String: Any])?["DesignCapacity"] as? NSNumber)?.doubleValue
        let mah = top ?? nested ?? 0
        if mah <= 0 { return 60 }
        return mah >= 8000 ? 130 : mah >= 5500 ? 65 : 30
    }()

    static let all: [RuleInfo] = [
        RuleInfo(id: .drainOnAC, title: "Draining while plugged in",
                 detail: "The adapter cannot keep up, so the battery is making up the difference. Trigger when the battery gives up at least this many watts.",
                 unit: "W", range: 0.5...50, step: 0.5, hasThreshold: true,
                 defaults: RuleConfig(enabled: true, threshold: 2, holdSeconds: 5, level: .alarm)),
        RuleInfo(id: .batteryFallingOnAC, title: "Battery level falling on adapter",
                 detail: "Catches a slow drain. Trigger when the charge has dropped this many points below its high mark since plugging in.",
                 unit: "pts", range: 1...20, step: 1, hasThreshold: true,
                 defaults: RuleConfig(enabled: true, threshold: 2, holdSeconds: 0, level: .alarm)),
        RuleInfo(id: .weakAdapter, title: "Underpowered adapter",
                 detail: "Trigger when the connected adapter has never offered this many watts (wrong charger, weak cable, hub or dock port). macOS reports only the wattage in force now, so a charger new to AI Watch can read low until the Mac asks it for more.",
                 unit: "W", range: 20...240, step: 5, hasThreshold: true,
                 defaults: RuleConfig(enabled: true, threshold: RuleInfo.expectedAdapterWatts, holdSeconds: 20, level: .notify)),
        RuleInfo(id: .adapterNearMax, title: "Adapter near its limit",
                 detail: "Trigger when the Mac pulls at least this share of the adapter's rating. The next step up is battery drain.",
                 unit: "%", range: 50...100, step: 1, hasThreshold: true,
                 defaults: RuleConfig(enabled: true, threshold: 95, holdSeconds: 10, level: .notify)),
        RuleInfo(id: .notCharging, title: "Plugged in but not charging",
                 detail: "Trigger when the battery is below this level, on the adapter, and gaining nothing.",
                 unit: "%", range: 10...95, step: 5, hasThreshold: true,
                 defaults: RuleConfig(enabled: true, threshold: 75, holdSeconds: 120, level: .notify)),
        RuleInfo(id: .unplugged, title: "Adapter disconnected",
                 detail: "Trigger when the Mac switches to battery power (cable pulled, outlet dead, charger failed).",
                 unit: "", range: 0...1, step: 1, hasThreshold: false,
                 defaults: RuleConfig(enabled: true, threshold: 0, holdSeconds: 2, level: .notify)),
        RuleInfo(id: .lowBattery, title: "Low battery",
                 detail: "Trigger when the charge is at or below this level and not rising.",
                 unit: "%", range: 5...60, step: 1, hasThreshold: true,
                 defaults: RuleConfig(enabled: true, threshold: 20, holdSeconds: 5, level: .alarm)),
        RuleInfo(id: .highLoad, title: "High system load",
                 detail: "Trigger when the Mac itself consumes at least this many watts.",
                 unit: "W", range: 20...250, step: 5, hasThreshold: true,
                 defaults: RuleConfig(enabled: false, threshold: 130, holdSeconds: 15, level: .notify)),
        RuleInfo(id: .hotBattery, title: "Hot battery",
                 detail: "Trigger when the battery reaches this temperature.",
                 unit: "°C", range: 30...60, step: 1, hasThreshold: true,
                 defaults: RuleConfig(enabled: true, threshold: 45, holdSeconds: 30, level: .notify)),
        RuleInfo(id: .aiMemory, title: "AI tools using a lot of memory",
                 detail: "Trigger when every AI tool together, with all they launched, holds at least this much memory.",
                 unit: "GB", range: 1...1024, step: 1, hasThreshold: true,
                 defaults: RuleConfig(enabled: true, threshold: RuleInfo.memoryGB(share: 0.5), holdSeconds: 30, level: .notify), group: "AI and memory"),
        RuleInfo(id: .sessionMemory, title: "One session using a lot of memory",
                 detail: "Trigger when a single AI session and what it launched holds at least this much memory.",
                 unit: "GB", range: 1...1024, step: 1, hasThreshold: true,
                 defaults: RuleConfig(enabled: true, threshold: RuleInfo.memoryGB(share: 0.25), holdSeconds: 30, level: .notify), group: "AI and memory"),
        RuleInfo(id: .runawayProcess, title: "Runaway process in a session",
                 detail: "Trigger when one process inside an AI session stays this busy (100% is one full core). Long test runs are normal, so the delay is long.",
                 unit: "%", range: 50...2400, step: 50, hasThreshold: true,
                 defaults: RuleConfig(enabled: true, threshold: 300, holdSeconds: 600, level: .notify), group: "AI and memory"),
        RuleInfo(id: .memoryPressure, title: "Memory pressure",
                 detail: "Trigger when macOS reports the Mac is short of memory (warning or critical). Apps slow down and swap grows.",
                 unit: "", range: 0...1, step: 1, hasThreshold: false,
                 defaults: RuleConfig(enabled: true, threshold: 0, holdSeconds: 15, level: .notify), group: "AI and memory"),
        RuleInfo(id: .swapUse, title: "Swap in use",
                 detail: "Trigger when this much memory has been pushed out to disk.",
                 unit: "GB", range: 1...256, step: 1, hasThreshold: true,
                 defaults: RuleConfig(enabled: true, threshold: 8, holdSeconds: 30, level: .notify), group: "AI and memory"),
    ]
    static let groups = ["Power", "AI and memory"]
    /// Rules about the battery or the charger, which mean nothing on a desktop Mac.
    var needsBattery: Bool { group == "Power" && id != .highLoad }
    static func info(_ id: RuleID) -> RuleInfo { all.first { $0.id == id }! }

    /// A default memory limit as a share of this Mac's memory, in whole gigabytes.
    static func memoryGB(share: Double) -> Double {
        max(2, (Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824 * share).rounded())
    }
}

enum MenuBarMode: String, Codable, CaseIterable, Identifiable {
    case input, system, battery, inputAndSystem, percentOfAdapter, aiMemory, aiCPU
    var id: String { rawValue }
    var label: String {
        switch self {
        case .input: return "Adapter input"
        case .system: return "System load"
        case .battery: return "Battery flow"
        case .inputAndSystem: return "Input and load"
        case .percentOfAdapter: return "Share of adapter"
        case .aiMemory: return "AI memory"
        case .aiCPU: return "AI processor"
        }
    }
    var example: String {
        switch self {
        case .input: return "54W"
        case .system: return "47W"
        case .battery: return "+7W"
        case .inputAndSystem: return "54W › 47W"
        case .percentOfAdapter: return "39%"
        case .aiMemory: return "24G"
        case .aiCPU: return "310%"
        }
    }
}

enum Density: String, Codable, CaseIterable, Identifiable {
    case compact, normal, comfortable
    var id: String { rawValue }
    var label: String { rawValue.capitalized }
    var scale: CGFloat { self == .compact ? 0.88 : self == .normal ? 1.0 : 1.18 }
    var menuBarPoints: CGFloat { self == .compact ? 12 : self == .normal ? 13 : 14.5 }
}

struct SettingsData: Codable, Equatable {
    var refreshInterval = 1.0
    var menuBarMode = MenuBarMode.input
    var rules: [String: RuleConfig] = [:]
    var alarmSound = "Siren"
    var notifySound = "Funk"
    var alarmRepeatSeconds = 3.0
    var speakAlarms = true
    var showOverlay = true
    var sendNotifications = true
    var renotifyMinutes = 10.0
    var forceVolume = false
    var forceVolumeLevel = 60.0
    var historyMinutes = 5.0
    var density = Density.normal
    var aiInterval = 2.0
    /// Battery buffer: while on, the two drain alerts stay quiet until the charge is at or below the floor.
    var bufferEnabled = false
    var bufferFloor = 80.0
    /// Adds the battery's charge ("79%") to the menu bar, ahead of the symbol. Laptops only.
    var showBatteryPercent = false
    /// Count replies and tokens from Claude Code's own records on this Mac (the Claude tab).
    var countClaudeActivity = true
    /// Dollar estimates in the Claude tab. API list prices, not a bill.
    var showDollarEstimates = true
    /// One notification each Monday morning with the week's totals.
    var weeklySummary = true

    init() {}

    /// Tolerant decoding: settings saved by an older version keep working when a field is added.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func get<T: Decodable>(_ k: CodingKeys, _ fallback: T) -> T { (try? c.decodeIfPresent(T.self, forKey: k)) ?? fallback }
        let d = SettingsData()
        refreshInterval = get(.refreshInterval, d.refreshInterval)
        menuBarMode = get(.menuBarMode, d.menuBarMode)
        rules = get(.rules, d.rules)
        alarmSound = get(.alarmSound, d.alarmSound)
        notifySound = get(.notifySound, d.notifySound)
        alarmRepeatSeconds = get(.alarmRepeatSeconds, d.alarmRepeatSeconds)
        speakAlarms = get(.speakAlarms, d.speakAlarms)
        showOverlay = get(.showOverlay, d.showOverlay)
        sendNotifications = get(.sendNotifications, d.sendNotifications)
        renotifyMinutes = get(.renotifyMinutes, d.renotifyMinutes)
        forceVolume = get(.forceVolume, d.forceVolume)
        forceVolumeLevel = get(.forceVolumeLevel, d.forceVolumeLevel)
        historyMinutes = get(.historyMinutes, d.historyMinutes)
        density = get(.density, d.density)
        aiInterval = get(.aiInterval, d.aiInterval)
        bufferEnabled = get(.bufferEnabled, d.bufferEnabled)
        bufferFloor = get(.bufferFloor, d.bufferFloor)
        showBatteryPercent = get(.showBatteryPercent, d.showBatteryPercent)
        countClaudeActivity = get(.countClaudeActivity, d.countClaudeActivity)
        showDollarEstimates = get(.showDollarEstimates, d.showDollarEstimates)
        weeklySummary = get(.weeklySummary, d.weeklySummary)
    }

    func rule(_ id: RuleID) -> RuleConfig { rules[id.rawValue] ?? RuleInfo.info(id).defaults }

    /// True while the charge is still above the owner's floor, so a drain on the adapter is allowed.
    func inBuffer(_ percent: Double) -> Bool { bufferEnabled && percent > bufferFloor }

    /// The charge to show in the menu bar ("79%"), ahead of the symbol, when the owner asked for it.
    /// nil when the option is off or the Mac has no battery.
    func batteryPercentText(percent: Double, hasBattery: Bool) -> String? {
        guard showBatteryPercent, hasBattery else { return nil }
        return "\(Int(percent.rounded()))%"
    }
}

final class Settings: ObservableObject {
    static let key = "settings.v1"
    @Published var data: SettingsData { didSet { if data != oldValue { save() } } }

    /// False for previews, so drawing test images never overwrites the owner's choices.
    var persist = true

    init() {
        if let raw = UserDefaults.standard.data(forKey: Settings.key),
           let d = try? JSONDecoder().decode(SettingsData.self, from: raw) {
            data = d
        } else if let old = UserDefaults(suiteName: "local.powerwatch"),
                  let raw = old.data(forKey: Settings.key),
                  let d = try? JSONDecoder().decode(SettingsData.self, from: raw) {
            // First launch on a Mac that ran Power Watch: carry over its thresholds, sounds and
            // text size, and the charger ratings it had learned.
            data = d
            if let adapters = old.dictionary(forKey: "adapters.v1"), UserDefaults.standard.dictionary(forKey: "adapters.v1") == nil {
                UserDefaults.standard.set(adapters, forKey: "adapters.v1")
            }
            if let raw = try? JSONEncoder().encode(d) { UserDefaults.standard.set(raw, forKey: Settings.key) }
        } else {
            data = SettingsData()
        }
    }

    private func save() {
        guard persist else { return }
        if let raw = try? JSONEncoder().encode(data) { UserDefaults.standard.set(raw, forKey: Settings.key) }
    }

    func resetRules() { data.rules = [:] }
}

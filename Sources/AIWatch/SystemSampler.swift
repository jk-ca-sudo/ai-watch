import Foundation
import Darwin

/// Use one instance per sampling queue. No sleeping or subprocesses in sample().
final class SystemSampler {
    private let host = mach_host_self()
    private let total = sysctlValue("hw.memsize", UInt64(0)) ?? ProcessInfo.processInfo.physicalMemory
    private let fast = Int(sysctlValue("hw.perflevel0.logicalcpu", Int32(0)) ?? 0)
    private let slow = Int(sysctlValue("hw.perflevel1.logicalcpu", Int32(0)) ?? 0)
    private var previousTicks: [integer_t]?
    private let energy = SystemEnergy()
    fileprivate var channelList: String { energy?.channelList ?? "unavailable" }

    init() {}
    deinit { mach_port_deallocate(mach_task_self_, host) }

    /// CPU and power cover the interval since the last sample. First call sets the baseline.
    func sample() -> SystemSnapshot {
        var s = SystemSnapshot()
        readCPU(&s)
        s.memoryTotalBytes = total
        readMemory(&s)
        s.memoryPressure = Self.pressure() ?? .normal
        s.swapUsedBytes = sysctlValue("vm.swapusage", xsw_usage())?.xsu_used ?? 0
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: s.thermalState = "nominal"
        case .fair: s.thermalState = "fair"
        case .serious: s.thermalState = "serious"
        case .critical: s.thermalState = "critical"
        @unknown default: s.thermalState = "unknown"
        }
        energy?.read(&s)
        return s
    }

    private func readCPU(_ s: inout SystemSnapshot) {
        var cores: natural_t = 0
        var count: mach_msg_type_number_t = 0
        var info: processor_info_array_t?
        guard host_processor_info(host, PROCESSOR_CPU_LOAD_INFO, &cores, &info, &count) == KERN_SUCCESS,
              let info else { previousTicks = nil; return }
        defer {
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info),
                          vm_size_t(count) * vm_size_t(MemoryLayout<integer_t>.stride))
        }
        let width = Int(CPU_STATE_MAX)
        guard Int(count) == Int(cores) * width else { previousTicks = nil; return }
        let now = UnsafeBufferPointer(start: info, count: Int(count))
        defer { previousTicks = Array(now) }
        guard let old = previousTicks, old.count == now.count else { return }

        func percent(_ range: Range<Int>) -> Double {
            var busy: UInt64 = 0, idle: UInt64 = 0
            for core in range {
                for state in 0..<width {
                    let i = core * width + state
                    // Mach exposes unsigned, wrapping 32-bit counters through integer_t.
                    let ticks = UInt64(UInt32(bitPattern: now[i] &- old[i]))
                    if state == CPU_STATE_IDLE { idle += ticks } else { busy += ticks }
                }
            }
            return 100 * Double(busy) / Double(max(1, busy + idle))
        }
        s.cpuTotalPercent = percent(0..<Int(cores))
        // Logical IDs start with perflevel1. On M5 Max these are Performance (0...11)
        // and Super (12...17), respectively the lower and higher tiers of this model.
        if slow > 0, fast > 0, slow + fast == Int(cores) {
            s.efficiencyCorePercent = percent(0..<slow)
            s.performanceCorePercent = percent(slow..<Int(cores))
        }
    }

    private func readMemory(_ s: inout SystemSnapshot) {
        var vm = vm_statistics64_data_t()
        let words = MemoryLayout.size(ofValue: vm) / MemoryLayout<integer_t>.stride
        var count = mach_msg_type_number_t(words)
        let status = withUnsafeMutablePointer(to: &vm) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: words) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        guard status == KERN_SUCCESS else { return }
        // Activity Monitor approximation: app (anonymous minus purgeable) + wired
        // + physical pages occupied by the compressor, excluding file-backed cache.
        let page = UInt64(vm_kernel_page_size)
        let app = UInt64(vm.internal_page_count - min(vm.internal_page_count, vm.purgeable_count))
        s.memoryCompressedBytes = UInt64(vm.compressor_page_count) * page
        s.memoryUsedBytes = min(total, (app + UInt64(vm.wire_count)) * page + s.memoryCompressedBytes)
    }

    fileprivate static func pressure() -> MemoryPressure? {
        switch sysctlValue("kern.memorystatus_vm_pressure_level", Int32(0)) {
        case 1: return .normal
        case 2: return .warning
        case 4: return .critical
        default: return nil
        }
    }
}

private func sysctlValue<T>(_ key: String, _ initial: T) -> T? {
    var value = initial
    var size = MemoryLayout<T>.size
    let status = withUnsafeMutableBytes(of: &value) {
        sysctlbyname(key, $0.baseAddress, &size, nil, 0)
    }
    return status == 0 && size == MemoryLayout<T>.size ? value : nil
}

// MARK: - Optional, read-only IOReport interface

private final class SystemEnergy {
    private typealias Channels = @convention(c) (CFString, CFString?, UInt64, UInt64, UInt64) -> Unmanaged<CFDictionary>?
    private typealias Subscribe = @convention(c) (CFAllocator?, CFMutableDictionary,
        UnsafeMutablePointer<Unmanaged<CFMutableDictionary>?>, UInt64, CFTypeRef?) -> Unmanaged<CFTypeRef>?
    private typealias Sample = @convention(c) (CFTypeRef, CFMutableDictionary, CFTypeRef?) -> Unmanaged<CFDictionary>?
    private typealias Delta = @convention(c) (CFDictionary, CFDictionary, CFTypeRef?) -> Unmanaged<CFDictionary>?
    private typealias Label = @convention(c) (CFDictionary) -> Unmanaged<CFString>?
    private typealias Value = @convention(c) (CFDictionary, Int32) -> Int64
    private typealias Count = @convention(c) (CFDictionary) -> Int32
    private typealias Bin = @convention(c) (CFDictionary, Int32) -> Unmanaged<CFString>?

    // Keep the dylib loaded for the lifetime of its function pointers and CF objects.
    private static let library = dlopen("/usr/lib/libIOReport.dylib", RTLD_LOCAL | RTLD_NOW)
    private static func symbol<T>(_ name: String, _ type: T.Type) -> T? {
        guard let library, let p = dlsym(library, name) else { return nil }
        return unsafeBitCast(p, to: type)
    }

    private let sample: Sample
    private let delta: Delta
    private let name: Label
    private let unit: Label
    private let value: Value
    private let count = symbol("IOReportStateGetCount", Count.self)
    private let bin = symbol("IOReportStateGetNameForIndex", Bin.self)
    private let residency = symbol("IOReportStateGetResidency", Value.self)
    private let subscription: CFTypeRef
    private let channels: CFMutableDictionary
    private var previous: (data: CFDictionary, time: TimeInterval)?
    private let clusterCount: Int
    let channelList: String

    private static func items(_ dict: CFDictionary) -> [NSDictionary] {
        (dict as NSDictionary)["IOReportChannels"] as? [NSDictionary] ?? []
    }

    /// Off on purpose. A review measured this histogram estimate against wall power and
    /// per-process energy: it overstated light-load CPU power several times over, fell when load
    /// rose, and cost about 10 ms a sample. Until a sound source exists, CPU power stays nil.
    private static let useClusterEstimate = false

    private static func isCluster(_ name: String) -> Bool {
        let rail = name.hasSuffix(" SRAM") ? String(name.dropLast(5)) : name
        return ["EACC", "PACC", "MACC"].contains(String(rail.prefix(4))) && rail.dropFirst(4).allSatisfy(\.isNumber)
    }

    private static func isANE(_ name: String) -> Bool {
        name == "ANE Energy" || (name.hasPrefix("ANE") && !name.dropFirst(3).isEmpty && name.dropFirst(3).allSatisfy(\.isNumber))
    }

    init?() {
        guard let copy = Self.symbol("IOReportCopyChannelsInGroup", Channels.self),
              let subscribe = Self.symbol("IOReportCreateSubscription", Subscribe.self),
              let sample = Self.symbol("IOReportCreateSamples", Sample.self),
              let delta = Self.symbol("IOReportCreateSamplesDelta", Delta.self),
              let name = Self.symbol("IOReportChannelGetChannelName", Label.self),
              let unit = Self.symbol("IOReportChannelGetUnitLabel", Label.self),
              let value = Self.symbol("IOReportSimpleGetIntegerValue", Value.self),
              let model = copy("Energy Model" as CFString, nil, 0, 0, 0)?.takeRetainedValue()
        else { return nil }
        self.sample = sample
        self.delta = delta
        self.name = name
        self.unit = unit
        self.value = value

        // On macOS 27 the CPU and ANE counters stayed frozen even during CPU
        // and Vision workloads. Avoid subscribing to them or reporting false zeros.
        let usePMP = ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27
        var found: [String] = []
        let selected = Self.items(model).filter { item in
            guard let n = name(item as CFDictionary)?.takeUnretainedValue() as String? else { return false }
            let u = unit(item as CFDictionary)?.takeUnretainedValue() as String? ?? "?"
            found.append("\(n) [\(u)]")
            return n == "GPU Energy" || (!usePMP && (n == "CPU Energy" || Self.isANE(n)))
        }

        // PMP reports a histogram of wattages for each CPU cluster and SRAM rail.
        var clusters: [NSDictionary] = []
        if Self.useClusterEstimate, usePMP, count != nil, bin != nil, residency != nil {
            for group in ["PMP", "PMP0", "PMP1"] {
                guard let dict = copy(group as CFString, "Energy" as CFString, 0, 0, 0)?.takeRetainedValue()
                else { continue }
                clusters += Self.items(dict).filter { item in
                    guard let n = name(item as CFDictionary)?.takeUnretainedValue() as String?,
                          Self.isCluster(n) else { return false }
                    found.append("\(group) \(n) [W bins]")
                    return true
                }
                if group == "PMP", !clusters.isEmpty { break } // aggregate or per die, never both
            }
        }
        clusterCount = clusters.count
        channelList = found.joined(separator: ", ")
        guard !selected.isEmpty || !clusters.isEmpty else { return nil }
        let request = (model as NSDictionary).mutableCopy() as! NSMutableDictionary
        request["IOReportChannels"] = selected + clusters
        var subscribed: Unmanaged<CFMutableDictionary>?
        let sub = subscribe(nil, request as CFMutableDictionary, &subscribed, 0, nil)?.takeRetainedValue()
        guard let channels = subscribed?.takeRetainedValue(), let sub else { return nil }
        subscription = sub
        self.channels = channels
    }

    private func watts(_ item: CFDictionary, seconds: Double) -> Double? {
        let energy = value(item, 0)
        guard energy >= 0 else { return nil }
        let scale: Double
        switch unit(item)?.takeUnretainedValue() as String? {
        case "J": scale = 1
        case "mJ": scale = 1e-3
        case "uJ", "µJ", "μJ": scale = 1e-6
        case "nJ": scale = 1e-9
        default: return nil
        }
        return Double(energy) * scale / seconds
    }

    private func clusterWatts(_ item: CFDictionary) -> Double? {
        guard let count, let bin, let residency else { return nil }
        let n = count(item)
        guard n >= 2 else { return nil }
        var total = 0.0, weighted = 0.0
        for i in 0..<n {
            guard let label = bin(item, i)?.takeUnretainedValue() as String?,
                  label.hasSuffix("W"),
                  let watts = Double(label.dropLast().trimmingCharacters(in: .whitespaces)),
                  watts.isFinite, watts >= 0 else { return nil }
            let ticks = Double(residency(item, i))
            guard ticks >= 0 else { return nil }
            total += ticks
            // The lowest bucket also contains fully idle intervals.
            if i > 0 { weighted += watts * ticks }
        }
        return total > 0 ? weighted / total : nil
    }

    func read(_ s: inout SystemSnapshot) {
        guard let data = sample(subscription, channels, nil)?.takeRetainedValue() else {
            previous = nil
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        defer { previous = (data, now) }
        guard let old = previous, now - old.time >= 0.05,
              let diff = delta(old.data, data, nil)?.takeRetainedValue() else { return }
        let seconds = now - old.time
        var rails: [Double] = []
        // Some Macs report both a whole-chip "ANE Energy" and per-part "ANE0", "ANE1": use one, not both.
        var aneWhole: Double?, aneParts: Double?
        for item in Self.items(diff) {
            let channel = item as CFDictionary
            guard let n = name(channel)?.takeUnretainedValue() as String? else { continue }
            if Self.isCluster(n) {
                if let w = clusterWatts(channel) { rails.append(w) }
                continue
            }
            guard let w = watts(channel, seconds: seconds) else { continue }
            if n == "GPU Energy" { s.gpuPowerW = w }
            if n == "CPU Energy" { s.cpuPowerW = w }
            if n == "ANE Energy" { aneWhole = w } else if Self.isANE(n) { aneParts = (aneParts ?? 0) + w }
        }
        if let ane = aneWhole ?? aneParts { s.neuralEnginePowerW = ane }
        if clusterCount > 0, rails.count == clusterCount { s.cpuPowerW = rails.reduce(0, +) }
    }
}

func systemSamplerSelfTest() -> Bool {
    var passed = true
    func check(_ label: String, _ ok: Bool) {
        print((ok ? "PASS  " : "FAIL  ") + label)
        if !ok { passed = false }
    }
    let sampler = SystemSampler()
    let first = sampler.sample()
    check("first sample has no deltas", first.cpuTotalPercent == 0 && first.cpuPowerW == nil &&
          first.gpuPowerW == nil && first.neuralEnginePowerW == nil)
    Thread.sleep(forTimeInterval: 1)
    let s = sampler.sample()
    check("total CPU in 0...100%", (0...100).contains(s.cpuTotalPercent))
    check("core tiers in 0...100% when available", [s.performanceCorePercent, s.efficiencyCorePercent]
        .compactMap { $0 }.allSatisfy { (0...100).contains($0) })
    check("memory used within physical memory", s.memoryUsedBytes > 0 && s.memoryUsedBytes <= s.memoryTotalBytes)
    check("physical memory matches hw.memsize", s.memoryTotalBytes == sysctlValue("hw.memsize", UInt64(0)))
    check("memory pressure decodes", SystemSampler.pressure() != nil)
    for (label, w) in [("CPU", s.cpuPowerW), ("GPU", s.gpuPowerW), ("Neural Engine", s.neuralEnginePowerW)] {
        check("\(label) in 0...400 W when available", w.map { (0...400).contains($0) } ?? true)
    }
    return passed
}

func systemSamplerProbe() -> String {
    let sampler = SystemSampler()
    _ = sampler.sample()
    Thread.sleep(forTimeInterval: 1)
    let s = sampler.sample()
    func format(_ value: Double?, _ suffix: String) -> String {
        value.map { String(format: "%.3f", $0) + suffix } ?? "unavailable"
    }
    return """
    CPU total \(format(s.cpuTotalPercent, "%")), performance \(format(s.performanceCorePercent, "%")), efficiency \(format(s.efficiencyCorePercent, "%"))
    Memory total \(s.memoryTotalBytes) B, used \(s.memoryUsedBytes) B, compressed \(s.memoryCompressedBytes) B
    Memory pressure \(s.memoryPressure.rawValue), swap used \(s.swapUsedBytes) B, thermal state \(s.thermalState)
    CPU \(format(s.cpuPowerW, " W")), GPU \(format(s.gpuPowerW, " W")), Neural Engine \(format(s.neuralEnginePowerW, " W"))
    IOReport energy channels: \(sampler.channelList)
    """
}

import Foundation
import IOKit

/// Read-only GPU statistics from the Apple silicon graphics driver.
final class GPUSampler {
    /// Keyed by each driver client's registry id, not by pid: one process owns several clients,
    /// and when it closes one, a per-pid total would fall and hide the work of the others.
    private var previous: [UInt64: UInt64] = [:]
    private var previousTime: UInt64?
    fileprivate private(set) var names: [Int32: String] = [:]

    /// Whole-GPU utilization plus each process's share of GPU time since the previous call.
    /// A share of 1 means the process kept the GPU busy for the whole interval.
    /// The first call establishes a baseline and returns no process shares.
    func sample() -> GPUSnapshot {
        var clients: [UInt64: (pid: Int32, time: UInt64)] = [:]
        names.removeAll(keepingCapacity: true)
        var snapshot = readDevice(into: &clients)
        let now = DispatchTime.now().uptimeNanoseconds
        // Samples a few milliseconds apart would turn one counter step into a huge share.
        if let then = previousTime, now > then, now - then < 50_000_000 { return snapshot }
        defer {
            previous = clients.mapValues(\.time)
            previousTime = now
        }
        guard let then = previousTime, now > then else { return snapshot }

        // accumulatedGPUTime is in nanoseconds. During steady Metal drawing on an M5 Max,
        // summed deltas / elapsed ns gave 35.7–36.2% against 36–37% Device Utilization.
        let elapsed = Double(now - then)
        var busy: [Int32: UInt64] = [:]
        for (id, client) in clients {
            // A client that was not there last time began at zero, so all of its time is new.
            let old = previous[id] ?? 0
            if client.time > old { busy[client.pid, default: 0] += client.time - old }
        }
        for (pid, ns) in busy {
            let share = min(1, Double(ns) / elapsed)
            if share >= 0.001 { snapshot.perPid[pid] = share }
        }
        return snapshot
    }

    private func readDevice(into totals: inout [UInt64: (pid: Int32, time: UInt64)]) -> GPUSnapshot {
        #if arch(arm64)
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator) == kIOReturnSuccess
        else { return GPUSnapshot() }
        defer { IOObjectRelease(iterator) }
        while case let device = IOIteratorNext(iterator), device != 0 {
            defer { IOObjectRelease(device) }
            let property = IORegistryEntryCreateCFProperty(device, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0)
            guard let stats = property?.takeRetainedValue() as? [String: Any],
                  let percent = stats["Device Utilization %"] as? NSNumber else { continue }
            readClients(of: device, into: &totals)
            return GPUSnapshot(deviceUtilization: min(1, max(0, percent.doubleValue / 100)),
                               inUseMemoryBytes: stats["In use system memory"] as? UInt64 ?? 0,
                               available: true)
        }
        #endif
        return GPUSnapshot()
    }

    // AGXDeviceUserClient entries are children of the accelerator. Direct service matching
    // for that class returns no entries on macOS 27.
    private func readClients(of device: io_service_t, into totals: inout [UInt64: (pid: Int32, time: UInt64)]) {
        var children: io_iterator_t = 0
        guard IORegistryEntryGetChildIterator(device, kIOServicePlane, &children) == kIOReturnSuccess else { return }
        defer { IOObjectRelease(children) }
        while case let client = IOIteratorNext(children), client != 0 {
            defer { IOObjectRelease(client) }
            var properties: Unmanaged<CFMutableDictionary>?
            guard IOObjectConformsTo(client, "AGXDeviceUserClient") != 0,
                  IORegistryEntryCreateCFProperties(client, &properties, kCFAllocatorDefault, 0) == kIOReturnSuccess,
                  let props = properties?.takeRetainedValue() as? [String: Any],
                  let creator = props["IOUserClientCreator"] as? String, creator.hasPrefix("pid "),
                  let usage = props["AppUsage"] as? [[String: Any]] else { continue }

            // "pid 431, WindowServer" — names can themselves contain commas.
            let parts = creator.dropFirst(4).split(separator: ",", maxSplits: 1)
            guard parts.count == 2, let pid = Int32(parts[0]) else { continue }
            var entry: UInt64 = 0
            guard IORegistryEntryGetRegistryEntryID(client, &entry) == kIOReturnSuccess else { continue }
            var time: UInt64 = 0
            for item in usage { time &+= item["accumulatedGPUTime"] as? UInt64 ?? 0 }
            totals[entry] = (pid, time)
            if names[pid] == nil { names[pid] = String(parts[1].drop(while: { $0 == " " })) }
        }
    }
}

func gpuSamplerSelfTest() -> Bool {
    var failures = 0
    func check(_ name: String, _ ok: Bool) {
        print((ok ? "PASS  " : "FAIL  ") + name)
        if !ok { failures += 1 }
    }
    let sampler = GPUSampler()
    let first = sampler.sample()
    Thread.sleep(forTimeInterval: 1)
    let second = sampler.sample()
    #if arch(arm64)
    check("GPU statistics available", first.available && second.available)
    check("GPU time counters readable", !sampler.names.isEmpty)
    #else
    // Intel Macs have no per-app graphics counters; the sampler must simply say so.
    check("GPU statistics reported as unavailable on Intel", !first.available && second.perPid.isEmpty)
    #endif
    check("GPU device utilization within 0...1", [first, second].allSatisfy { (0...1).contains($0.deviceUtilization) })
    check("first GPU sample has no process shares", first.perPid.isEmpty)
    check("GPU process shares within 0.001...1", second.perPid.values.allSatisfy { (0.001...1).contains($0) })

    // Device readings have their own refresh window. Use the higher endpoint and allow
    // 25 percentage points for a short burst between readings and overlapping client work.
    let limit = max(first.deviceUtilization, second.deviceUtilization) + 0.25
    check("summed GPU shares plausible", second.perPid.values.reduce(0, +) <= limit)
    return failures == 0
}

func gpuSamplerProbe() -> String {
    let sampler = GPUSampler()
    _ = sampler.sample()
    Thread.sleep(forTimeInterval: 1)
    let snapshot = sampler.sample()
    guard snapshot.available else { return "GPU statistics unavailable" }
    let top = snapshot.perPid.sorted {
        $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value
    }.prefix(10)
    var lines = [String(format: "GPU: %.1f%% busy, %.1f MiB in use",
                        snapshot.deviceUtilization * 100, Double(snapshot.inUseMemoryBytes) / 1_048_576)]
    if top.isEmpty { lines.append("No process reached 0.1% GPU use.") }
    for (pid, share) in top {
        let prefix = String(format: "%6.2f%%  %6d  ", share * 100, pid)
        lines.append(prefix + (sampler.names[pid] ?? "Unknown"))
    }
    return lines.joined(separator: "\n")
}

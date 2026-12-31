import Foundation
import Darwin

/// Keep one sampler across ticks so that a new process always starts with zero deltas.
final class ProcessSampler {
    private struct Identity {
        let ppid: pid_t
        let uid: uid_t
        let name: String
        let start: Date
    }

    private struct Counters {
        let timeNS: UInt64
        let cpuTicks: UInt64
        let energyNJ: UInt64
        let memory: UInt64
    }

    private struct Previous {
        let start: Date
        let name: String
        let path: String
        let args: [String]
        let cwd: String
        let counters: Counters?
    }

    private var previous: [pid_t: Previous] = [:]
    private let nsPerTick: Double
    private let uid = geteuid()
    private var buffer = [UInt8](repeating: 0, count: Int(ARG_MAX))

    init() {
        var base = mach_timebase_info_data_t()
        mach_timebase_info(&base)
        nsPerTick = Double(base.numer) / Double(base.denom)
    }

    /// Every visible process. CPU is percent of one core and power is average watts since the last sample.
    func sample() -> [ProcSample] {
        let pids = allPIDs()
        var result: [ProcSample] = []
        var next: [pid_t: Previous] = [:]
        result.reserveCapacity(pids.count)
        next.reserveCapacity(pids.count)
        var missing = Set<pid_t>()

        func append(_ pid: pid_t, _ info: Identity) {
            let cached = previous[pid]
            let old = cached?.start == info.start ? cached : nil
            // The start time survives exec(), so a shell that execs into a tool keeps its identity
            // but changes its program. A changed name, or an earlier empty read, means read again.
            let fresh = old?.name == info.name ? old : nil
            let path = (fresh?.path).flatMap { $0.isEmpty ? nil : $0 } ?? executablePath(pid)
            let args = info.uid == uid ? ((fresh?.args).flatMap { $0.isEmpty ? nil : $0 } ?? arguments(pid)) : []
            let cwd = info.uid == uid ? ((fresh?.cwd).flatMap { $0.isEmpty ? nil : $0 } ?? workingFolder(pid)) : ""
            // Other users' processes refuse this call every time; do not pay for the refusal.
            var current = info.uid == uid || uid == 0 ? counters(pid) : nil
            var cpu = 0.0, power = 0.0
            if let now = current, let last = old?.counters, now.timeNS > last.timeNS, now.timeNS - last.timeNS < 50_000_000 {
                // Two samples a few milliseconds apart would turn one counter step into a huge
                // rate. Keep the older baseline and report nothing this time.
                current = Counters(timeNS: last.timeNS, cpuTicks: last.cpuTicks, energyNJ: last.energyNJ, memory: now.memory)
            } else if let now = current, let last = old?.counters, now.timeNS > last.timeNS {
                let elapsedNS = Double(now.timeNS - last.timeNS)
                if now.cpuTicks >= last.cpuTicks {
                    cpu = 100 * Double(now.cpuTicks - last.cpuTicks) * nsPerTick / elapsedNS
                }
                if now.energyNJ >= last.energyNJ {
                    power = Double(now.energyNJ - last.energyNJ) / elapsedNS
                }
            }
            next[pid] = Previous(start: info.start, name: info.name, path: path, args: args, cwd: cwd, counters: current)
            result.append(ProcSample(pid: pid, ppid: info.ppid, name: info.name, path: path, args: args, cwd: cwd,
                                     startTime: info.start, cpuPercent: cpu, memoryBytes: current?.memory ?? 0,
                                     energyNanojoules: current?.energyNJ ?? 0, powerW: power))
        }

        for pid in pids {
            var bsd = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.stride)
            guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsd, size) == size else {
                missing.insert(pid)
                continue
            }
            let name = bsd.pbi_name.0 == 0 ? string(bsd.pbi_comm) : string(bsd.pbi_name)
            let start = Date(timeIntervalSince1970: Double(bsd.pbi_start_tvsec) + Double(bsd.pbi_start_tvusec) / 1e6)
            append(pid, Identity(ppid: pid_t(bsd.pbi_ppid), uid: bsd.pbi_uid, name: name, start: start))
        }
        if !missing.isEmpty { readMissing(missing, capacity: pids.count + 64, append) }
        previous = next
        return result
    }

    private func allPIDs() -> ArraySlice<pid_t> {
        var capacity = max(256, Int(proc_listallpids(nil, 0)) + 64)
        while true {
            var pids = [pid_t](repeating: 0, count: capacity)
            let n = Int(proc_listallpids(&pids, Int32(capacity * MemoryLayout<pid_t>.stride)))
            if n < capacity { return pids.prefix(max(0, n)) }
            capacity *= 2
        }
    }

    /// BSD info can deny access to other users' processes even when ps can list them.
    private func readMissing(_ missing: Set<pid_t>, capacity: Int, _ append: (pid_t, Identity) -> Void) {
        func add(_ row: kinfo_proc) {
            let time = row.kp_proc.p_un.__p_starttime
            let start = Date(timeIntervalSince1970: Double(time.tv_sec) + Double(time.tv_usec) / 1e6)
            append(row.kp_proc.p_pid, Identity(ppid: row.kp_eproc.e_ppid, uid: row.kp_eproc.e_ucred.cr_uid,
                                               name: string(row.kp_proc.p_comm), start: start))
        }

        let stride = MemoryLayout<kinfo_proc>.stride
        var rows = [kinfo_proc](repeating: kinfo_proc(), count: capacity)
        var size = capacity * stride
        var mib = [CTL_KERN, KERN_PROC, KERN_PROC_ALL]
        if sysctl(&mib, 3, &rows, &size, nil, 0) == 0 {
            for row in rows.prefix(size / stride) where missing.contains(row.kp_proc.p_pid) { add(row) }
        } else {
            // Some sandboxes allow individual lookups only.
            for pid in missing {
                var row = kinfo_proc()
                var query = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
                size = stride
                if sysctl(&query, 4, &row, &size, nil, 0) == 0, size == stride { add(row) }
            }
        }
    }

    /// The folder a process is working in. Read once per process: tools rarely move after starting.
    private func workingFolder(_ pid: pid_t) -> String {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.stride)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return "" }
        return withUnsafeBytes(of: &info.pvi_cdir.vip_path) { raw in
            String(decoding: raw.prefix(while: { $0 != 0 }), as: UTF8.self)
        }
    }

    private func counters(_ pid: pid_t) -> Counters? {
        var usage = rusage_info_v6()
        let status = withUnsafeMutablePointer(to: &usage) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V6, $0)
            }
        }
        guard status == 0 else { return nil }
        // On Apple silicon, yes used ~5.6 W in ri_energy_nj while ri_billed_energy stayed zero.
        return Counters(timeNS: DispatchTime.now().uptimeNanoseconds, cpuTicks: usage.ri_user_time + usage.ri_system_time,
                        energyNJ: usage.ri_energy_nj, memory: usage.ri_phys_footprint)
    }

    /// Fixed-size C name fields can use every byte.
    private func string<T>(_ field: T) -> String {
        withUnsafeBytes(of: field) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }

    private func executablePath(_ pid: pid_t) -> String {
        let count = proc_pidpath(pid, &buffer, UInt32(4 * MAXPATHLEN))
        return count > 0 ? String(decoding: buffer.prefix(Int(count)), as: UTF8.self) : ""
    }

    private func arguments(_ pid: pid_t) -> [String] {
        var mib = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = buffer.count
        let header = MemoryLayout<Int32>.size
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0, size > header else { return [] }
        let argc = Int(buffer.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) })
        // Skip the executable path and padding. Stop at argc so the environment stays private.
        guard argc > 0, argc <= size - header,
              let end = buffer[header..<size].firstIndex(of: 0),
              var start = buffer[end..<size].firstIndex(where: { $0 != 0 }) else { return [] }
        var args: [String] = []
        for _ in 0..<argc {
            guard let zero = buffer[start..<size].firstIndex(of: 0) else { return [] }
            args.append(String(decoding: buffer[start..<zero], as: UTF8.self))
            start = zero + 1
        }
        return args
    }
}

/// Exercise real CPU counters and process lifetimes without needing elevated privileges.
func processSamplerSelfTest() -> Bool {
    var failures = 0
    func check(_ name: String, _ ok: Bool) {
        print((ok ? "PASS  " : "FAIL  ") + name)
        if !ok { failures += 1 }
    }

    let busy = Process(), idle = Process()
    busy.executableURL = URL(fileURLWithPath: "/usr/bin/yes")
    busy.standardOutput = FileHandle.nullDevice
    idle.executableURL = URL(fileURLWithPath: "/bin/sleep")
    idle.arguments = ["30"]
    defer {
        for child in [busy, idle] where child.isRunning {
            child.terminate()
            child.waitUntilExit()
        }
    }
    do {
        try idle.run()
        try busy.run()
    } catch {
        check("start test children", false)
        return false
    }

    let sampler = ProcessSampler()
    let first = sampler.sample()
    let me = first.first { $0.pid == getpid() }
    check("current process has the correct parent and nonzero footprint", me?.ppid == getppid() && (me?.memoryBytes ?? 0) > 0)
    let sleeper = first.first { $0.pid == idle.processIdentifier }
    check("same-user child has its path and argv", sleeper?.path == idle.executableURL?.path &&
          sleeper?.args == ["/bin/sleep", "30"])
    check("first sample has zero CPU and power", first.allSatisfy { $0.cpuPercent == 0 && $0.powerW == 0 })
    Thread.sleep(forTimeInterval: 1)
    let second = sampler.sample()
    let loaded = second.first { $0.pid == busy.processIdentifier }
    let sleeping = second.first { $0.pid == idle.processIdentifier }
    // The floor is low on purpose: on a Mac that is already busy, a spinning child gets less than a full core.
    check("busy child uses 20 to 110 percent CPU", loaded.map { (20...110).contains($0.cpuPercent) } ?? false)
    check("idle child uses under 1 percent CPU", sleeping.map { $0.startTime == sleeper?.startTime && $0.cpuPercent < 1 } ?? false)
    busy.terminate()
    busy.waitUntilExit()
    check("exited child disappears", loaded != nil && !sampler.sample().contains { $0.pid == busy.processIdentifier })
    return failures == 0
}

/// Report names only. Command lines can contain private data.
func processSamplerProbe() -> String {
    let sampler = ProcessSampler()
    _ = sampler.sample()
    Thread.sleep(forTimeInterval: 1)
    let rows = sampler.sample()
    func table(_ title: String, _ sorted: [ProcSample]) -> String {
        var lines = [title, "    PID     CPU       MiB    Watts  Name"]
        for p in sorted.prefix(10) {
            lines.append(String(format: "%7d %6.1f%% %9.1f %8.3f  ", p.pid, p.cpuPercent,
                                Double(p.memoryBytes) / 1_048_576, p.powerW) + p.name)
        }
        return lines.joined(separator: "\n")
    }
    return table("Top 10 by CPU", rows.sorted { $0.cpuPercent > $1.cpuPercent }) + "\n\n"
        + table("Top 10 by memory", rows.sorted { $0.memoryBytes > $1.memoryBytes })
}

# Accuracy and Measurement Limits

This document lists every figure AI Watch reports, where it comes from, whether it is measured directly or derived, how it was checked, and where it has limits.

## Power and battery figures

AI Watch reads live power sensors directly from the Apple System Management Controller (`AppleSMC`) via IOKit with no admin rights (`Sources/AIWatch/SMC.swift`, `Sources/AIWatch/PowerReader.swift`). If a Mac's SMC lacks the power keys (`PDTR` and `PSTR`), the app falls back to the `AppleSmartBattery` IORegistry entry, which macOS refreshes only every 30 to 60 seconds, and displays a warning in the Power tab.

| Figure | Source | Measured or derived | Known limits |
| --- | --- | --- | --- |
| Adapter input power (`inputW`) | SMC key `PDTR` (W); fallback `AppleSmartBattery` `PowerTelemetryData.SystemPowerIn` (mW) | Measured | Set to 0 W when macOS reports battery power. Fallback updates ~30 to 60 s behind. |
| System load (`systemW`) | Apple silicon laptops: adapter input minus battery flow, from the same second's readings. Desktops and Intel Macs: SMC key `PSTR` (W); fallback `PowerTelemetryData.SystemLoad` (mW) | Derived (Apple silicon laptops) or measured | Total draw of the Mac itself (chip, display, memory, SSD, peripherals), not wall plug draw before charger losses. `PSTR` is not used on Apple silicon laptops because it runs about a second behind the other two readings. For a second or two while the charger changes voltage, the adapter and battery readings are out of step and the load can read high or low. |
| Battery flow (`batteryW`) | SMC key `B0AP` (mW); or `B0AC * B0AV` (mA * mV); fallback `Voltage * InstantAmperage` | Measured (`B0AP`) or derived (`V * A`) | Positive means charging, negative means discharging. |
| Delivering voltage and current (`inputV`, `inputA`) | SMC keys `VD0R` and `ID0R`; fallback `PowerTelemetryData` | Measured | Set to 0 when on battery. |
| Battery charge (`percent`) | SMC key `BUIC`, fallback `BRSC`, then `AppleSmartBattery` `CurrentCapacity` | Measured | Integer or coarse percent steps depending on hardware. |
| Battery temperature (`tempC`) | SMC key `B0AT` (`raw / 10 - 273.15` C); fallback `AppleSmartBattery` `Temperature / 100` | Measured | Values outside -20 C to 100 C are discarded as invalid. |
| Current power contract (`contractW`, `contractV`) | IOKit `IOPSCopyExternalPowerAdapterDetails()` (`Watts`, `AdapterVoltage`) | Measured | Updates on plug/contract events and reflects only the contract currently negotiated, not the charger's maximum rating. |
| Adapter rating (`ratedW`) and share (`adapterUse`) | Highest `contractW` seen for this charger fingerprint (or manual override in Display > Connected adapter), stored in `adapters.v1`; `adapterUse = inputW / ratedW` | Derived | See Charger contract behavior below. |

### Charger contract behavior

macOS reports a charger's wattage as the USB Power Delivery contract currently in force, not the charger's printed rating. During testing, a 140 W charger reported 140 W (28 V) under load and later stepped down to 94 W (20 V) when the Mac needed less power.

To avoid false "Adapter near its limit" or "Underpowered adapter" alerts when a charger steps down, AI Watch fingerprints each adapter using its IOKit metadata and remembers the highest wattage it has offered. Until a new charger has been asked for full power, it can read low. You can enter the wattage printed on the charger under **Display > Connected adapter** (or via `--set-adapter-rating <watts>`).

### Intel and Apple silicon SMC decoding

Apple silicon Macs store SMC values little-endian (commonly as `flt `). Intel Macs store integer SMC values big-endian and use big-endian fixed-point types such as `sp78` and `sp96`. Fixed-point decoding is verified by unit tests in `--selftest`, and live SMC reads passed command-line checks on a 2019 Intel Core i3 iMac (macOS 15.8), MacBook Pro M5 Max (macOS 27.3), MacBook Pro M1 Pro (macOS 27.3), and Mac mini M6 (macOS 27.2).

## Per-process and per-session AI figures

AI Watch samples running processes off the main thread (`Sources/AIWatch/ProcessSampler.swift`, `Sources/AIWatch/GPUSampler.swift`, `Sources/AIWatch/AIClassifier.swift`, `Sources/AIWatch/AIMonitor.swift`).

| Figure | Source | Measured or derived | How it was checked | Known limits |
| --- | --- | --- | --- | --- |
| Per-process CPU (`cpuPercent`) | `proc_pid_rusage(..., RUSAGE_INFO_V6)` delta of `ri_user_time + ri_system_time`, converted with `mach_timebase_info`, divided by elapsed `DispatchTime` (100% = one full core) | Derived | Checked against `ps` (within 2 percentage points). Self-test checks a busy `yes` child (60% to 110%) and an idle `sleep` child (< 1%). | 0 on the first sample. Samples under 50 ms apart reuse the earlier baseline. Processes that start and exit between ticks are missed. Returns 0 for other users' processes and system daemons without admin rights. |
| Per-process memory (`memoryBytes`) | `proc_pid_rusage(..., RUSAGE_INFO_V6)` field `ri_phys_footprint` | Measured | Matches the physical footprint Activity Monitor labels Memory; self-test checks nonzero footprint on the current process. | Returns 0 for other users' processes and system daemons without admin rights. |
| Per-process power (`powerW`) | `proc_pid_rusage(..., RUSAGE_INFO_V6)` delta of `ri_energy_nj` (nanojoules) divided by elapsed nanoseconds | Derived | Verified live on Apple silicon (a single `yes` loop read about 5.6 W in `ri_energy_nj` while `ri_billed_energy` stayed 0). | 0 on the first sample. Unavailable (0) for other users' processes and system daemons without admin rights. Reflects kernel-attributed process energy, not display, backlight, SSD, or regulator losses, so summed process watts are normally lower than SMC `systemW`. |
| Per-app graphics share (`gpuShare`) | Apple silicon `IOAccelerator` child `AGXDeviceUserClient` `AppUsage` (`accumulatedGPUTime` in ns), tracked per driver client registry ID, summed per PID and divided by elapsed ns | Derived | Checked on an M5 Max during steady Metal drawing: summed per-app shares read 35.7% to 36.2% against 36% to 37% whole-GPU `Device Utilization %` (about 36% each). Self-test verifies shares stay plausible relative to whole-GPU utilization. | 0 on the first sample. Shares below 0.1% are omitted. Unavailable on Intel Macs (`n/a`). Overlapping clients and different refresh windows can cause summed shares to differ slightly from whole-GPU utilization. |

### Session grouping limits

- Every child process launched by an AI tool inherits the nearest matching AI ancestor's session.
- If a child process outlives its AI tool and is re-parented to `launchd` (`ppid == 1`), it has no AI ancestor and is excluded from AI totals.
- Short-lived child processes that finish between sampling intervals are not seen.
- Work running inside a Linux VM (such as Docker-hosted Open WebUI), monolithic editors (Zed), and generic VS Code extension hosts are not attributed to AI tools.

## Whole-system figures

Collected by `Sources/AIWatch/SystemSampler.swift` and `Sources/AIWatch/GPUSampler.swift`.

| Figure | Source | Measured or derived | Known limits |
| --- | --- | --- | --- |
| Total CPU and core tiers | Mach `host_processor_info(..., PROCESSOR_CPU_LOAD_INFO)` tick deltas, split by `hw.perflevel0.logicalcpu` and `hw.perflevel1.logicalcpu` | Derived | 0 on the first sample. Core-tier percentages appear in `--ai-probe` and sensor probes. |
| System memory used and compressed | `hw.memsize` and Mach `host_statistics64(..., HOST_VM_INFO64)`: `(internal - purgeable + wired + compressed) * pageSize` | Derived | Approximates Activity Monitor's Memory Used by excluding file-backed cache. |
| Memory pressure | `sysctl` `kern.memorystatus_vm_pressure_level` (1 normal, 2 warning, 4 critical) | Measured | Discrete OS level only. |
| Swap used | `sysctl` `vm.swapusage` (`xsu_used`) | Measured | Whole-Mac swap; macOS does not report swap per process. |
| Thermal state | `ProcessInfo.processInfo.thermalState` | Measured | Discrete states: nominal, fair, serious, critical. |
| Whole-GPU utilization and GPU memory | Apple silicon `IOAccelerator` `PerformanceStatistics` (`Device Utilization %`, `In use system memory`) | Measured | Unavailable on Intel Macs. |
| Whole-chip GPU power (`gpuPowerW`) | Private `/usr/lib/libIOReport.dylib` `Energy Model` channel `GPU Energy` delta over elapsed time | Derived | Printed by `--ai-probe`; not currently shown as a separate card in the menu bar UI. Because `libIOReport` is a private Apple library, it is loaded dynamically and degrades to unavailable if absent or changed. |

## History figures

Long-term totals (`Sources/AIWatch/HistoryStore.swift`) integrate live samples over each elapsed interval:

- Energy (`energyWh`, `systemWh`, `adapterWh`, `batteryDrainOnACWh`): watts multiplied by `interval / 3600`.
- Processor (`cpuCoreSeconds`): `(cpuPercent / 100) * interval` (3600 core-seconds equals one full core busy for one hour).
- Graphics (`gpuSeconds`): `gpuShare * interval`.
- Memory (`averageMemoryGB`, `peakMemoryGB`): weighted average of `memoryGB * interval / activeSeconds`, and simultaneous peak across concurrent sessions.

Known limits of history:

- Any gap longer than 30 seconds (such as Mac sleep) is dropped so time asleep never inflates totals.
- While the menu bar panel is closed, AI sampling runs at least every 5 seconds (`max(aiInterval, 5)`) to keep background overhead low. Very brief spikes between 5-second ticks are missed.
- AI share of energy compares summed per-process energy (`ri_energy_nj`) against whole-Mac energy (`systemWh`). Because `ri_energy_nj` excludes display, peripherals, and power-supply losses, AI's share of total Mac energy is conservative compared with total wall power.
- Simulated drain drills are excluded from history.
- Each sample is attributed to the calendar day (in your Mac's local time zone) in which it ended.

## What macOS does not expose

AI Watch omits or hides figures that macOS does not expose reliably without admin rights:

- **Neural Engine (NPU) use**: macOS has no per-process Neural Engine counter. On macOS 27, the whole-chip `IOReport` ANE counter does not move even during Vision workloads, so AI Watch does not subscribe to it on macOS 27 or newer and hides the reading. On older macOS releases where `IOReport` reports a whole-chip ANE channel, the UI can show whole-chip watts only (untested on macOS 14 through 26).
- **Per-app and live graphics use on Intel Macs**: Intel Macs lack Apple silicon `AGXDeviceUserClient` counters, so `GPUSampler` returns unavailable (`n/a`) on `x86_64`.
- **Per-process energy, CPU, and memory for other users and system daemons**: macOS refuses `proc_pid_rusage` without admin privileges, so those processes report 0.
- **CPU package power**: On macOS 27, `IOReport`'s `CPU Energy` counter stays frozen. A PMP cluster-histogram estimate was implemented, checked against wall power and per-process energy, and turned off (`useClusterEstimate = false` in `SystemSampler.swift`): it overstated light-load CPU power several times over, fell when load rose, and cost about 10 ms per sample. On macOS versions earlier than 27, `IOReport`'s `CPU Energy` channel is still read by `--ai-probe` if exposed, though not shown in the menu bar panel.

# Changelog

All notable changes to AI Watch are documented in this file.

The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project uses [Semantic Versioning](https://semver.org/).

## [2.0.0] - 2026-12-31

### Added

- **Claude tab**: replies and tokens Claude Code produced on this Mac today, over 7 days and over 30 days, counted from Claude Code's own local records, with an optional estimate at API list prices. No sign-in and no network. Switches in Settings turn the count or the dollar figures off.
- **Weekly summary**: one notification each Monday morning with the last 7 days' AI energy, share of the Mac's energy, processor time and peak memory. Can be turned off in Settings.

## [1.1.2] - 2026-12-31

### Added

- **Battery charge in the menu bar** (Settings, off by default): shows the charge ahead of the symbol, as in "79% ⚡ 94W". Laptops only.

### Changed

- **Menu bar text is one point larger** at each text size (12, 13 and 14.5 points for Compact, Normal and Comfortable).

## [1.1.1] - 2026-12-30

### Fixed

- **System load ran one second behind** the adapter and battery readings on Apple silicon laptops, so the three numbers (and the figures in a drain alert) did not add up. Load is now worked out from the same second's adapter and battery readings.

## [1.1.0] - 2026-12-30

### Added

- **Battery buffer** (Alerts tab, off by default): lets the battery cover short peaks on the adapter without a drain alert. While the charge is above the level you choose (80% to start), "Draining while plugged in" and "Battery level falling on adapter" stay quiet; at that level or lower they work as before. The panel and menu bar still show the drain.

## [1.0.0] - 2026-12-29

First release of AI Watch.

### Added

- **Power monitoring**: once-a-second readings of adapter input watts, system load watts, and battery charge or drain watts via AppleSMC (with slow IORegistry fallback), plus charger power contract tracking, remembered highest charger wattages, manual charger rating override, live power chart, and automatic desktop Mac support (hiding battery and charger features).
- **Live AI monitoring**: per-tool and per-session tracking of processor, memory footprint, Apple silicon graphics share, and per-process energy across 29 recognized AI tools (coding agents, desktop assistants, AI editors, and local model, audio, and image tools). Each session includes the tool itself plus every child process it launches, with nearest-ancestor grouping so nested tools are never double-counted.
- **System indicators**: whole-Mac memory usage bar (AI vs. all apps), memory pressure, swap used, whole-GPU utilization on Apple silicon, and thermal state.
- **History**: local daily usage totals in `~/Library/Application Support/AI Watch/history.json` covering Today, 7 days, 30 days, and All time (since install or last reset), per tool and per project, plus AI use compared with everything else on the Mac.
- **Alerts**: 14 configurable rules across Power and AI/memory with Notify and Alarm levels, a red on-screen alarm banner that shows over Focus and full-screen apps, spoken warnings, a built-in two-tone siren, optional volume raise, snooze controls, a 25-second simulated Drain drill, and a local alert log at `~/Library/Logs/AIWatch/events.log`. The plugged-in battery drain alarm names the AI session drawing the most.
- **Menu bar and display options**: 7 menu bar display modes, Compact/Normal/Comfortable text scaling, configurable power and AI refresh intervals, and Open at login via `SMAppService`.
- **Universal build and CLI tools**: universal `arm64` + `x86_64` build script (`build.sh`), DMG packager (`package.sh`), automated test suite (`--selftest`), and command-line diagnostics (`--probe`, `--ai-probe`, `--sample`, `--set-adapter-rating`, `--login-item`, `--render`, `--silent`, `--open`, `--drill`).

### Known limitations

- Builds are ad-hoc signed and not notarized yet, so macOS requires a one-time **Open Anyway** approval in System Settings > Privacy & Security.
- No automatic updates yet.
- Tested as a full menu bar app on MacBook Pro M5 Max (macOS 27.3). On MacBook Pro M1 Pro (macOS 27.3), Mac mini M6 (macOS 27.2), and iMac 2019 Intel Core i3 (macOS 15.8), only the command-line sensor probes and automated test suite were run. macOS 14 itself has not been tested.
- Neural Engine use (on macOS 27), graphics stats on Intel Macs, CPU package power, and per-process stats for other users' processes and system daemons are not available from macOS without admin rights and are omitted or shown as `n/a`.

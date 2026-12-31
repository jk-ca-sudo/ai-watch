<img src="docs/hero.png" alt="AI Watch: see what AI is costing your Mac. The AI tab and the History tab of the menu bar app.">

# AI Watch

**See what AI is costing your Mac.** A free menu bar app for macOS that shows the processor, memory, graphics and watts used by every AI tool and everything it launches, live and over time.

**[Download AI Watch 1.0.0](https://github.com/jk-ca-sudo/ai-watch/releases/latest)** · macOS 14 or newer · Apple silicon and Intel · [How to install](#install)


AI Watch is a macOS menu bar app that shows, live, what AI tools and everything they launch cost your Mac, per tool and per session: processor, memory, graphics, and watts. A session is a tool's own process plus every test, build, and script it started. It also includes every feature of its sister app, [Power Watch](https://github.com/jk-ca-sudo/power-watch): once-a-second readings of watts arriving from the charger, watts the Mac is using, and watts going into or out of the battery, with an alarm when the battery drains while plugged in that names the AI session drawing the most. It is a universal build (Apple silicon and Intel) for macOS 14 or newer, and works on both laptops and desktop Macs (battery and charger features hide on desktops).

<p>
  <img src="docs/ai-light.png" width="390" alt="The AI tab in light mode: AI processor, memory, graphics and power, AI versus everything else, and a card for each tool with its sessions">
  <img src="docs/ai-dark.png" width="390" alt="The AI tab in dark mode">
</p>

The AI tab: what each tool and each session costs right now, and how AI compares with everything else on the Mac.

<p>
  <img src="docs/history-light.png" width="390" alt="The History tab in light mode: AI energy, share of the Mac, processor time and peak memory for today, with totals for each tool and project">
  <img src="docs/history-dark.png" width="390" alt="The History tab in dark mode">
</p>

The History tab: today, 7 days, 30 days, or everything since install.

<p>
  <img src="docs/claude-light.png" width="390" alt="The Claude tab in light mode: replies today, their worth at API prices, and a table of replies, tokens written and API value for today, 7 days and 30 days">
  <img src="docs/claude-dark.png" width="390" alt="The Claude tab in dark mode">
</p>

The Claude tab: what Claude Code did on this Mac, counted from its own records.

<p>
  <img src="docs/now-light.png" width="390" alt="The Power tab: adapter input, system load, battery flow, adapter use and a live chart">
  <img src="docs/alarm-light.png" width="390" alt="The Power tab during a drain: battery out 25 W, adapter at its limit, alerts showing">
</p>

The Power tab on an ordinary moment, and when the charger cannot keep up (shown with the built-in drill). When that happens this banner takes over the top of the screen:

<img src="docs/banner.png" width="600" alt="Red banner: Draining while plugged in, with Silence and Snooze buttons">

The tools, projects and figures in the AI and History images are made-up demo data.


## Why I built this

My new MacBook Pro M5 Max was chewing through its battery while it was plugged in. I had several Claude sessions going at once, plus heavy Python test runs and builds. Together they pulled more power than the charger could deliver, so the battery quietly made up the difference. macOS does not warn you when this happens.

I first built [Power Watch](https://github.com/jk-ca-sudo/power-watch) to catch that drain as soon as it starts. Then I wanted to know which AI session was responsible, and what AI work was costing the Mac overall. AI Watch puts live per-tool and per-session tracking, usage history, and AI memory alerts alongside the power monitor.

## What it shows

### Power

- Live once-a-second readings of adapter input watts, system load watts, and battery charge or drain watts.
- Adapter headroom, peak and average draw, current power contract (watts and volts), delivered voltage and current, and battery charge and temperature.
- A scrolling power chart covering 2, 5, 15, or 30 minutes.
- Seven menu bar display options: adapter input, system load, battery flow, input and load, share of adapter, AI memory, or AI processor. An optional switch adds the battery charge ahead of the symbol, as in "79% ⚡ 94W".
- On desktop Macs, battery and charger tiles, rules, and details hide themselves.

### AI

- Live totals for AI processor, AI memory, AI graphics, and AI power, plus split bars comparing AI tools with everything else on the Mac for processor, memory, graphics and power.
- Whole-Mac indicators for memory pressure, swap used, whole-GPU utilization, and thermal state (plus whole-chip Neural Engine power on macOS versions that report it).
- One card per running AI tool, split into sessions. Clicking a session expands its top processes. Every child process (shells, compilers, test runners, scripts) is counted under the session that started it.

### Claude Code activity (new in 2.0)

- The **Claude** tab counts the replies and tokens Claude Code produced on this Mac today, over 7 days and over 30 days. It reads the records Claude Code already keeps on your Mac (`~/.claude/projects`); it does not sign in anywhere or use the network.
- An estimate of what the same work would cost at API list prices. It is not a bill, and a switch in **Settings** hides it.
- The first count reads every record and can take a few minutes on a Mac with a long history; after that only new records are read, every 15 minutes or when you press **Count again**.
- Turn it off with **Settings > Claude Code > Count Claude Code activity**.

### Weekly summary (new in 2.0)

Each Monday morning AI Watch sends one notification with what AI tools used over the last 7 days: energy, share of the Mac's energy, processor time and peak memory. Turn it off under **Settings > Weekly summary**.

### History

AI Watch records daily totals on your Mac so you can review Today, 7 days, 30 days, and All (since install or your last reset). For each range it shows the energy AI tools used, their share of everything the Mac used, processor time, and peak memory. It breaks usage down per tool and per project, charts each day for the 7 and 30 day ranges, and totals the time and energy the battery drained while plugged in. A Reset button erases the record and starts again.

### Alerts

Alerts come in two levels:

- **Notify**: posts a Notification Center alert (if enabled), plays the notify sound (default: Funk), and reminds every 10 minutes while the condition lasts (except Adapter disconnected).
- **Alarm**: posts a Notification Center alert, shows a red on-screen banner over Focus and full-screen apps, speaks the warning aloud, and repeats the alarm sound (default: a built-in two-tone Siren every 3 seconds) until it clears or you silence or snooze it. An optional setting can raise system volume if muted or low.

When the battery drains while plugged in, the alarm names the AI session drawing the most power (or the busiest by processor when per-process energy is unavailable). You can snooze alerts for 15 minutes, 1 hour, or 4 hours from the panel footer, or run a 25-second simulated **Drain drill** at the bottom of the **Settings** tab to check the alarm path without changing anything on your Mac.

**Battery buffer** (off by default): under heavy load a Mac on its adapter dips into the battery for short peaks. Turn the buffer on at the top of the **Alerts** tab and the two drain alerts stay quiet while the charge is above the level you pick (80% to start). At that level or lower they work as usual, and the panel and menu bar still show the drain.

<p>
  <img src="docs/alerts-light.png" width="390" alt="The Alerts tab in light mode: the Battery buffer card switched on and set to stay quiet above 80 percent, then a card for each alert with its switch, trip point and delay">
  <img src="docs/alerts-dark.png" width="390" alt="The Alerts tab in dark mode">
</p>

| Alert | Default trigger | Default response |
| --- | --- | --- |
| Draining while plugged in* | Battery discharging 2 W or more on AC, for 5 s | Alarm |
| Battery level falling on adapter* | Charge drops 2 points below its high mark on AC, immediately | Alarm |
| Underpowered adapter* | Adapter has never offered the expected minimum (130 W for 16-inch MacBook Pro class, 65 W for 14-inch class, 30 W for MacBook Air class; 60 W fallback), for 20 s | Notify |
| Adapter near its limit* | Adapter draw at 95% or more of rating, for 10 s | Notify |
| Plugged in but not charging* | Battery below 75% on AC and gaining under 0.5 W, for 2 min | Notify |
| Adapter disconnected* | Switched to battery power, for 2 s (silent if app starts on battery) | Notify |
| Low battery* | Charge at or below 20% and not rising, for 5 s | Alarm |
| High system load | Off by default (130 W or more for 15 s when enabled) | Notify |
| Hot battery* | Battery temperature 45 C or higher, for 30 s | Notify |
| AI tools using a lot of memory | All AI tools together hold 50% of this Mac's physical memory (whole GB, minimum 2 GB), for 30 s | Notify |
| One session using a lot of memory | One AI session holds 25% of this Mac's physical memory (whole GB, minimum 2 GB), for 30 s | Notify |
| Runaway process in a session | One process inside an AI session stays at 300% processor (3 cores) or higher, for 10 min | Notify |
| Memory pressure | macOS reports warning or critical memory pressure, for 15 s | Notify |
| Swap in use | 8 GB or more swapped to disk, for 30 s | Notify |

*Battery and charger rules hide themselves and never fire on desktop Macs. All thresholds, hold times, and response levels can be changed in the **Alerts** tab.

## Recognized AI tools

AI Watch matches 29 tools using exact executable names, `.app` bundles, and interpreter entry points (never loose substring matching, so look-alikes such as `Amphetamine` or MacPaw's `Gemini.app` are ignored):

- **Coding agents**: Claude Code, Codex, Gemini CLI, GitHub Copilot (standalone CLI/language server and separable VS Code Copilot processes), Aider, Goose, OpenCode, Amp, T3 Code.
- **Desktop assistants**: Claude, Claude Duet, ChatGPT.
- **AI editors**: Cursor, Windsurf, Antigravity, Kiro.
- **Local models, audio, and image tools**: Ollama, LM Studio, llama.cpp, MLX (`mlx_lm`, `mlx_vlm`), Jan, Msty, Open WebUI (native Python or `uv`), whisper.cpp, MacWhisper, Draw Things, DiffusionBee, ComfyUI, Apple Intelligence (on-device foundation-model daemons only; legacy Siri and generic system services are excluded).

When one AI tool launches another (for example, T3 Code launching `claude`), the inner tool starts its own session and is not double-counted under the outer app.

Intentionally omitted: **Zed** (AI features run inside the monolithic `zed` binary and cannot be separated from ordinary editing), generic **VS Code** extension hosts (which bundle all extensions together), and Docker-hosted **Open WebUI** (opaque inside the Linux VM). See [CONTRIBUTING.md](CONTRIBUTING.md) to add a tool.

## Install

The app is ad-hoc signed and not notarized with an Apple Developer ID yet, so macOS will block the first launch until you approve it once.

1. Download `AIWatch-1.0.0.dmg` from the [GitHub releases page](https://github.com/jk-ca-sudo/ai-watch/releases).
2. Open the disk image and drag **AI Watch.app** into **Applications**.
3. Open AI Watch from Applications. macOS will say it cannot verify the developer. Click **Done** (or **OK**).
4. Open **System Settings > Privacy & Security**, scroll down to Security, and click **Open Anyway** next to AI Watch. Confirm with your password or Touch ID. You only do this once per download.
5. Allow notifications when asked if you want Notification Center alerts.

A status icon and watt reading appear in the menu bar. Click it to open the panel. To launch AI Watch automatically, open **Display > Startup** and turn on **Open at login**.

There are no automatic updates yet. When a new version is released, download it and replace the copy in Applications.

## What it cannot show, and why

- **Neural Engine (NPU) use**: macOS does not expose Neural Engine usage per app. On macOS 27, the whole-chip Neural Engine counter does not move, so AI Watch hides the reading there.
- **Graphics use on Intel Macs**: Intel Macs do not expose the Apple silicon graphics driver's per-client counters. AI Watch reports graphics as `n/a` on Intel instead of guessing.
- **Other users' processes and system daemons**: macOS denies per-process energy, processor, and memory footprint queries (`proc_pid_rusage`) for other users' processes without admin rights.
- **CPU package power**: On macOS 27, the whole-chip CPU energy counter stays frozen. A cluster-histogram estimate was tested against wall power and per-process energy, found unsound, and switched off.

## Where the numbers come from

AI Watch reads adapter, system, and battery watts directly from the System Management Controller (SMC) with no admin rights, per-process processor, memory footprint, and energy from `libproc` (`proc_pid_rusage`), per-app graphics time on Apple silicon from the graphics driver's per-client counters, memory pressure, swap, and thermal state from the kernel, and GPU power from `libIOReport` when available. Because macOS reports only the charger power contract currently in force (a 140 W charger can drop to 94 W at 20 V when idle), AI Watch remembers the highest wattage each charger has offered and lets you enter the printed rating under **Display > Connected adapter**. See [ACCURACY.md](ACCURACY.md) for the source, verification, and limits of every number.

## Privacy

AI Watch makes no network connections, sends no telemetry, and requires no account. It reads process names, executable paths, working folders, and command-line arguments of your own processes in memory only; command-line arguments are never stored, logged, or shown, and session names come only from folder names, recognized folder options, and local model names. Only your settings, remembered charger wattages, alert event log, daily history totals, and the Claude Code activity counts are saved locally on your Mac; see [PRIVACY.md](PRIVACY.md) for exact file locations and removal commands.

## Tested hardware

| Mac | macOS | What was tested | Result |
| --- | --- | --- | --- |
| MacBook Pro M5 Max | macOS 27.3 | Full menu bar app, live sensors, automated test suite | Pass (development Mac) |
| MacBook Pro M1 Pro | macOS 27.3 | Command-line sensor probes and automated test suite only | Pass |
| Mac mini M6 (desktop) | macOS 27.2 | Command-line sensor probes and automated test suite only | Pass |
| iMac 2019 Intel Core i3 (desktop) | macOS 15.8 | Command-line sensor probes and automated test suite only | Pass |

On the M1 Pro, Mac mini M6, and 2019 Intel iMac, only the command-line sensor readings and the automated test suite were run; the menu bar panel itself was not opened on those machines. The app targets macOS 14.0, but macOS 14 itself has not been tested.

## Building from source

Requires macOS 14 or newer and Xcode Command Line Tools (`swiftc`). There are no external package dependencies.

```bash
git clone https://github.com/jk-ca-sudo/ai-watch.git
cd ai-watch
./build.sh
```

- `./build.sh` compiles a universal binary (`arm64` and `x86_64`) into `dist/AI Watch.app`, ad-hoc signs it, and runs the automated test suite (`--selftest`).
- `./build.sh --install` builds, tests, copies `AI Watch.app` to `/Applications`, and launches it.
- `./package.sh` runs `./build.sh`, creates `dist/AIWatch-<version>.dmg` with `Read me first.txt`, and prints its SHA-256 checksum.

### Command-line flags

Run the binary inside the app bundle (`"/Applications/AI Watch.app/Contents/MacOS/AIWatch"` or `"dist/AI Watch.app/Contents/MacOS/AIWatch"`):

| Flag | What it does |
| --- | --- |
| `--selftest` | Runs the automated test suite and exits with code 0 on pass or 1 on failure. |
| `--probe` | Prints raw SMC power sensor keys and decoded values, then exits. |
| `--ai-probe` | Runs two sampling passes 1 second apart and prints live AI tools, sessions, and system figures, then exits. |
| `--sample [N]` | Prints `N` live power readings 1 second apart (default 5), then exits. |
| `--set-adapter-rating <watts>` | Saves a manual wattage rating for the currently connected adapter, then exits. |
| `--login-item on\|off` | Turns Open at login on or off, then exits. |
| `--render <folder>` | Writes light and dark PNG previews of the panel and alarm banner to `<folder>`, then exits. |
| `--silent` | Starts the app with alert sounds and speech muted. |
| `--open` | Opens the menu bar panel 1 second after launch. |
| `--drill` | Runs the 25-second simulated drain drill 2 seconds after launch. |

## Planned for later

Not included yet:

- Signed and notarized builds with automatic updates.
- A multi-day soak test.
- Token counts for tools other than Claude Code.
- Local-model detail (which model is loaded and token speed).

## Development note

AI Watch was built with AI coding agents (Claude, with Codex and Antigravity agents writing and cross-reviewing modules).

## License

MIT. See [LICENSE](LICENSE).

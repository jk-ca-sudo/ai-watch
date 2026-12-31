# Privacy

Everything AI Watch reads and records stays on your Mac.

- No network connections of any kind.
- No telemetry, analytics, crash uploads, or update checks.
- No account or sign-in.

## What AI Watch reads in memory

To measure power and group running AI tools into sessions, AI Watch reads local macOS counters without admin rights:

- **Hardware power and battery sensors**: adapter watts, voltage, current, battery flow, charge percentage, temperature, and adapter metadata (such as model, manufacturer, family code, adapter ID, name, USB power profiles, and serial string if reported by IOKit) to identify chargers locally.
- **System counters**: CPU load, physical memory use, memory pressure, swap use, thermal state, Apple silicon GPU utilization, and optional whole-chip power counters from `libIOReport`.
- **Running processes**:
  - For all visible processes: PID, parent PID, short process name, start time, and executable path (when readable).
  - For your own user account's processes only: working folder (`PROC_PIDVNODEPATHINFO`), command-line arguments (`KERN_PROCARGS2`), and per-process processor, memory footprint, and energy counters (`proc_pid_rusage`). Other users' processes and system daemons do not have arguments, working folders, or resource counters read.

- **Claude Code's own records** (only while **Count Claude Code activity** is on, the default): the files Claude Code keeps under `~/.claude/projects`. From each reply AI Watch reads the time, the model name, the token counts, the session id, the project folder name, the working folder path, the git branch, and the name of the first tool used. It does not keep prompts, replies, or file contents.

When you enable the optional **Raise the volume if muted or low** setting under **Sounds** (off by default), AI Watch runs a local AppleScript during an alarm to check and raise macOS output volume.

## What is never stored, logged, or shown

- **Command-line arguments** are inspected in memory only to recognize interpreter-hosted tools (such as Node or Python CLIs) and extract safe session labels. Raw arguments are never written to disk, written to the log, or shown in the UI.
- **Environment variables** are never read. When reading `KERN_PROCARGS2`, AI Watch stops at `argc` before the environment block begins.
- **Typed prompts, chat text, and file contents** are never read or stored. Session names come only from working folder names (skipping system paths, `.app` bundles, `/Users/<username>`, generic folders such as `src` or `build`, and opaque hashes or UUIDs), recognized folder options (such as `--cwd` or `--workspace`), documented project path positions (`opencode` and `codex app`), and, for local model runners only, recognized model options or subcommands (such as `ollama run <model>` or `--model`). A second filter (`AIMonitor.safeTitle`) drops anything empty, longer than 40 characters, starting with `-`, containing `/` or a newline, or longer than 3 words before a session title can appear in the UI, notifications, logs, or history.

## What is written to disk

AI Watch writes only to these local locations:

1. **Settings and remembered charger wattages** (`~/Library/Preferences/local.aiwatch.plist`, macOS defaults domain `local.aiwatch`):
   - `settings.v1`: your display, sound, refresh interval, and alert rule settings.
   - `adapters.v1`: the highest observed or manually entered wattage for each charger fingerprint.
2. **Alert event log** (`~/Library/Logs/AIWatch/events.log`):
   - Timestamped lines for app launch, fired and cleared alerts, snoozes, drills, and history resets.
   - Alert lines can include a session's title (a project folder name or local model name) and the short executable name of a busy process inside that session.
3. **Usage history** (`~/Library/Application Support/AI Watch/history.json`):
   - Daily aggregated totals per tool and per session label (project folder name or local model name, or empty when none is known), plus daily whole-Mac energy, drain-on-AC, peak AI memory, and alarm counts.
   - If the file is ever unreadable on launch, AI Watch moves the corrupt copy aside as `history-corrupt-<timestamp>.json` in the same folder instead of overwriting it silently.
4. **Claude Code activity counts** (`~/Library/Application Support/AI Watch/claude-activity.db`, only while **Count Claude Code activity** is on):
   - One row per Claude Code reply with its time, model name, token counts, session id, project folder name, working folder path, git branch and first tool name, plus the list of record files already counted (their paths). No prompt or reply text.
5. **Notification Center** (when **Post alerts to Notification Center** is on):
   - Alert banners delivered to macOS Notification Center can display the same session titles (project folder names or local model names) and process names as the event log.
6. **Login item** (only if you turn on **Open at login**):
   - Registers AI Watch with macOS through `SMAppService`.

Because project folder names (and local model names for local runners) serve as session titles, they appear in `history.json` and can appear in alert notifications and `events.log`.

## How to erase everything

1. If you turned on **Open at login**, turn it off first under **Display > Startup** in the menu bar panel, or run:

   ```bash
   "/Applications/AI Watch.app/Contents/MacOS/AIWatch" --login-item off
   ```

2. Quit AI Watch from the menu bar panel (**Quit** button). Quit before deleting preferences so macOS does not rewrite cached defaults.

3. Remove the settings domain, alert log, history folder, and app bundle:

   ```bash
   defaults delete local.aiwatch
   rm -rf ~/Library/Logs/AIWatch
   rm -rf "$HOME/Library/Application Support/AI Watch"
   rm -rf "/Applications/AI Watch.app"
   ```

If you only want to clear your usage history without removing the app, use the reset control in the app or delete `"$HOME/Library/Application Support/AI Watch/history.json"` while the app is quit.

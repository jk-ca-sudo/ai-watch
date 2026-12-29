import Foundation

/// Data-driven recognition rule for one AI tool.
///
/// Matches are exact on executable names, `.app` bundle path components, and argv script/module
/// tokens — never loose substring matches — so look-alikes such as `claude-backup.sh`,
/// `Amphetamine`, or MacPaw's `Gemini.app` do not match.
struct AIToolRule: Equatable {
    /// Recognizes a tool launched through an interpreter such as `node`, `python3`, or `uv`.
    struct ScriptMatch: Equatable {
        /// Allowed interpreter families/basenames (lowercased). `"python"` matches `python`,
        /// `python3`, and `python3.<n>`; `"node"` matches `node`, `nodejs`, `bun`, and `deno`.
        var interpreters: [String] = []
        /// Exact case-sensitive basename of the script argument (first non-flag arg after argv[0]).
        var scriptBasenames: [String] = []
        /// Consecutive path components (case-insensitive) that must appear in the entry script
        /// path (e.g. `["@anthropic-ai", "claude-code"]`).
        var argPathComponentSequences: [[String]] = []
        /// Path component prefixes (case-insensitive, with `-` / `.` boundary) inside the script
        /// argument, e.g. `"github.copilot"` matches `github.copilot-1.250.0` or `github.copilot-chat-0.23.0`.
        var scriptPathComponentPrefixes: [String] = []
        /// Interpreter entry tokens (case-insensitive), e.g. `["-m", "mlx_lm.server"]`.
        var argTokenSequences: [[String]] = []
    }

    var tool: AITool
    /// Exact executable names (case-sensitive, matched against `sample.name` and basename of `sample.path`).
    var exactNames: [String] = []
    /// Electron/desktop app display names (case-sensitive). Matches `<App>`, `<App> Helper`,
    /// and `<App> Helper (<Variant>)`.
    var electronAppNames: [String] = []
    /// Exact `.app` bundle directory names matched as whole path components (case-insensitive).
    var appBundles: [String] = []
    /// `.app` bundle name prefixes matched as `<Prefix>.app` or `<Prefix> <Suffix>.app`
    /// (e.g. `"T3 Code"` matches `T3 Code.app` and `T3 Code (Beta).app`).
    var appBundlePrefixes: [String] = []
    /// Consecutive path components in `sample.path` (case-insensitive).
    var pathComponentSequences: [[String]] = []
    /// Interpreter + argv patterns for CLI/server tools hosted by Node, Python, etc.
    var scriptMatches: [ScriptMatch] = []
    /// Confidence/verification note for maintainers.
    var note: String = ""
}

/// Pure classifier that maps running processes into AI tools and their sessions.
///
/// Nesting rule (documented so no process is ever counted twice):
/// 1. Each recognized outermost bundle path owns one session, even across disjoint process
///    trees. A distinct CLI or server can override the bundle match.
/// 2. Outside those bundles, a process that directly matches tool T is a **session root**
///    whenever its parent does not belong to tool T (either the parent has no AI tool, or it
///    belongs to a *different* AI tool).
/// 3. If a process directly matches tool T and its parent already belongs to tool T (such as an
///    Electron Helper process, or a nested `ollama runner`), it joins its parent's session.
/// 4. If a process has no direct tool match (e.g. `zsh`, `python`, `pytest`, `swift`, `cargo`, `git`),
///    it inherits its parent's session. Thus the nearest matching ancestor always wins, and a coding
///    agent CLI launched inside an Electron app (such as T3 Code or Claude Desktop spawning `claude`)
///    starts its own session under its own tool and is excluded from the parent app's session.
/// 5. Orphans: when an unmatched child outlives its AI tool and is re-parented to `launchd` (`ppid == 1`),
///    it has no matching ancestor and is intentionally excluded from any session.
enum AIClassifier {
    /// Catalog of known AI tools.
    ///
    /// Exact names and app bundles are indexed separately. Interpreter rules
    /// with overlapping entry points are tried in catalog order.
    ///
    /// Intentionally omitted:
    /// - **Zed**: AI features run in-process inside the monolithic `zed` binary and cannot be separated
    ///   from ordinary editing.
    /// - **VS Code**: generic `Visual Studio Code.app` / `Code Helper (Plugin)` extension hosts bundle
    ///   all extensions together and are left out. Separable Copilot language-server processes ARE
    ///   captured under `github-copilot` below.
    static let catalog: [AIToolRule] = [
        // --- Coding-agent CLIs & language servers (ordered before wrapper apps) ---
        AIToolRule(
            tool: AITool(id: "claude-code", name: "Claude Code", kind: .codingAgent),
            // Verified on macOS (`claude` binary). Case-sensitive so `"Claude"` belongs to Claude.app.
            exactNames: ["claude"],
            scriptMatches: [
                .init(
                    interpreters: ["node"],
                    scriptBasenames: ["claude", "claude-code"],
                    argPathComponentSequences: [["@anthropic-ai", "claude-code"]]
                ),
            ],
            note: "High confidence: verified `claude` binary on macOS and `@anthropic-ai/claude-code` npm package."
        ),
        AIToolRule(
            tool: AITool(id: "codex", name: "Codex", kind: .codingAgent),
            // Verified on macOS (`codex` binary; standalone package child is under its ppid tree).
            exactNames: ["codex", "codex-cli"],
            scriptMatches: [
                .init(
                    interpreters: ["node"],
                    scriptBasenames: ["codex", "codex-cli"],
                    argPathComponentSequences: [["@openai", "codex"]]
                ),
            ],
            note: "High confidence: verified `codex` binary on macOS and `@openai/codex` npm package."
        ),
        AIToolRule(
            tool: AITool(id: "gemini-cli", name: "Gemini CLI", kind: .codingAgent),
            // Case-sensitive lowercase `gemini` avoids matching MacPaw's `Gemini.app` duplicate finder.
            exactNames: ["gemini", "gemini-cli"],
            scriptMatches: [
                .init(
                    interpreters: ["node"],
                    scriptBasenames: ["gemini", "gemini-cli"],
                    argPathComponentSequences: [["@google", "gemini-cli"]]
                ),
            ],
            note: "High confidence for `gemini` CLI and `@google/gemini-cli`; intentionally does not match `Gemini.app`."
        ),
        AIToolRule(
            tool: AITool(id: "github-copilot", name: "GitHub Copilot", kind: .codingAgent),
            // Standalone Copilot CLI / language server binaries plus separable VS Code extension processes.
            exactNames: ["copilot-language-server", "copilot-agent", "github-copilot-cli", "copilot"],
            pathComponentSequences: [
                ["@github", "copilot-language-server"],
                ["@github", "copilot"],
            ],
            scriptMatches: [
                .init(
                    interpreters: ["node", "code helper", "code helper (plugin)", "electron"],
                    scriptBasenames: ["copilot-language-server", "github-copilot-cli", "copilot"],
                    argPathComponentSequences: [
                        ["@github", "copilot-language-server"],
                        ["@github", "copilot"],
                        ["copilot-language-server"],
                    ],
                    scriptPathComponentPrefixes: ["github.copilot"]
                ),
            ],
            note: "Medium-high confidence: matches standalone Copilot CLI/LSP and separable VS Code Copilot processes; generic VS Code extension hosts are excluded."
        ),
        AIToolRule(
            tool: AITool(id: "aider", name: "Aider", kind: .codingAgent),
            exactNames: ["aider"],
            scriptMatches: [
                .init(
                    interpreters: ["python", "uv"],
                    scriptBasenames: ["aider"],
                    argTokenSequences: [["-m", "aider"], ["run", "aider"]]
                ),
            ],
            note: "High confidence: `aider` console script or `python -m aider`."
        ),
        AIToolRule(
            tool: AITool(id: "goose", name: "Goose", kind: .codingAgent),
            // `goose` CLI (Rust) and `goosed` local server daemon; Goose Desktop uses `Goose.app`.
            exactNames: ["goose", "goosed"],
            electronAppNames: ["Goose"],
            appBundles: ["Goose.app"],
            note: "Require Goose-specific evidence for the short CLI name to exclude database tools."
        ),
        AIToolRule(
            tool: AITool(id: "opencode", name: "OpenCode", kind: .codingAgent),
            exactNames: ["opencode"],
            electronAppNames: ["OpenCode", "OpenCode Desktop"],
            appBundles: ["OpenCode.app", "OpenCode Desktop.app"],
            scriptMatches: [
                .init(
                    interpreters: ["node"],
                    scriptBasenames: ["opencode"],
                    argPathComponentSequences: [["opencode-ai"]]
                ),
            ],
            note: "High confidence for `opencode` CLI; medium confidence for `OpenCode.app` / `OpenCode Desktop.app`."
        ),
        AIToolRule(
            tool: AITool(id: "amp", name: "Amp", kind: .codingAgent),
            // Case-sensitive lowercase `amp` avoids matching macOS `AMPDevices`/`AMPLibrary` and `Amphetamine`.
            exactNames: ["amp"],
            scriptMatches: [
                .init(
                    interpreters: ["node"],
                    scriptBasenames: ["amp"],
                    argPathComponentSequences: [
                        ["@sourcegraph", "amp"],
                        ["@ampcode", "cli"],
                    ]
                ),
            ],
            note: "Medium-high confidence: `amp` CLI and `@sourcegraph/amp` / `@ampcode/cli`; short name requires additional evidence."
        ),

        // --- AI desktop apps & agentic editors ---
        AIToolRule(
            tool: AITool(id: "claude-desktop", name: "Claude", kind: .cloudAssistant),
            // Verified on macOS: `/Applications/Claude.app/Contents/MacOS/Claude` and `Claude Helper*`.
            electronAppNames: ["Claude"],
            appBundles: ["Claude.app"],
            note: "High confidence: verified `Claude.app` and `Claude Helper*` on macOS."
        ),
        AIToolRule(
            tool: AITool(id: "claude-duet", name: "Claude Duet", kind: .cloudAssistant),
            appBundles: ["Claude Duet.app"],
            note: "Aibo and its detached computer-use XPC helper are identified by the outer bundle."
        ),
        AIToolRule(
            tool: AITool(id: "t3-code", name: "T3 Code", kind: .codingAgent),
            // Verified on macOS: `/Applications/T3 Code (Beta).app/Contents/MacOS/T3 Code (Beta)` + Helpers.
            // Also matches release `T3 Code.app` and processes named `T3`.
            electronAppNames: ["T3 Code", "T3 Code (Beta)", "T3"],
            appBundles: ["T3.app"],
            appBundlePrefixes: ["T3 Code"],
            note: "High confidence: verified `T3 Code (Beta).app` on macOS; also covers `T3 Code.app` and `T3`."
        ),
        AIToolRule(
            tool: AITool(id: "chatgpt", name: "ChatGPT", kind: .cloudAssistant),
            electronAppNames: ["ChatGPT"],
            appBundles: ["ChatGPT.app"],
            note: "High confidence: OpenAI's macOS `ChatGPT.app` bundle and executable."
        ),
        AIToolRule(
            tool: AITool(id: "cursor", name: "Cursor", kind: .editor),
            exactNames: ["cursor-agent"],
            electronAppNames: ["Cursor"],
            appBundles: ["Cursor.app"],
            note: "High confidence: `Cursor.app`, `Cursor Helper*`, and `cursor-agent` CLI."
        ),
        AIToolRule(
            tool: AITool(id: "windsurf", name: "Windsurf", kind: .editor),
            // Windsurf's bundled Codeium/Cascade language server lives inside `Windsurf.app`.
            electronAppNames: ["Windsurf"],
            appBundles: ["Windsurf.app"],
            note: "High confidence for `Windsurf.app` and Helpers; not certain whether newer releases rename the bundle (e.g. Devin Desktop)."
        ),
        AIToolRule(
            tool: AITool(id: "antigravity", name: "Antigravity", kind: .editor),
            // Verified on macOS: `/Applications/Antigravity.app`, `Antigravity Helper*`, and `~/.local/bin/agy`.
            exactNames: ["agy", "antigravity"],
            electronAppNames: ["Antigravity"],
            appBundles: ["Antigravity.app"],
            note: "High confidence: verified `Antigravity.app`, Helpers, and `agy` CLI on macOS."
        ),
        AIToolRule(
            tool: AITool(id: "kiro", name: "Kiro", kind: .editor),
            exactNames: ["kiro", "kiro-cli"],
            electronAppNames: ["Kiro"],
            appBundles: ["Kiro.app"],
            note: "Medium-high confidence: `Kiro.app` (Electron/VS Code fork) and `kiro`/`kiro-cli`; not verified live on this Mac."
        ),

        // --- Local model servers, runtimes, UIs, audio & image tools ---
        AIToolRule(
            tool: AITool(id: "ollama", name: "Ollama", kind: .localModel),
            // `Ollama.app` GUI, `ollama` CLI/server/runner (`ollama runner`), and legacy `ollama_llama_server`.
            exactNames: ["Ollama", "ollama", "ollama_llama_server"],
            appBundles: ["Ollama.app"],
            note: "High confidence: `Ollama.app`, `ollama` server/runner, and `ollama_llama_server`."
        ),
        AIToolRule(
            tool: AITool(id: "lm-studio", name: "LM Studio", kind: .localModel),
            // `lms` is LM Studio's CLI and `llmster` is its headless daemon.
            exactNames: ["lms", "llmster"],
            electronAppNames: ["LM Studio"],
            appBundles: ["LM Studio.app"],
            note: "High confidence for `LM Studio.app` and Helpers; medium confidence for `lms`/`llmster` CLI names."
        ),
        AIToolRule(
            tool: AITool(id: "llama-cpp", name: "llama.cpp", kind: .localModel),
            // Deliberately omits legacy generic names `main` and `server`.
            exactNames: [
                "llama-server", "llama-cli", "llama-run", "llama-bench",
                "llama-quantize", "llama-embedding", "llama-mtmd-cli",
            ],
            note: "High confidence: official `llama-*` binaries from llama.cpp."
        ),
        AIToolRule(
            tool: AITool(id: "mlx", name: "MLX", kind: .localModel),
            exactNames: [
                "mlx_lm", "mlx_lm.server", "mlx_lm.generate", "mlx_lm.chat",
                "mlx_lm.lora", "mlx_lm.convert", "mlx_lm.fuse", "mlx_lm.cache_prompt",
                "mlx_vlm", "mlx_vlm.server", "mlx_vlm.generate",
            ],
            scriptMatches: [
                .init(
                    interpreters: ["python", "uv"],
                    scriptBasenames: [
                        "mlx_lm", "mlx_lm.server", "mlx_lm.generate", "mlx_lm.chat",
                        "mlx_lm.lora", "mlx_lm.convert", "mlx_lm.fuse",
                        "mlx_vlm", "mlx_vlm.server", "mlx_vlm.generate",
                    ],
                    argTokenSequences: [
                        ["-m", "mlx_lm"],
                        ["-m", "mlx_lm.server"],
                        ["-m", "mlx_lm.generate"],
                        ["-m", "mlx_lm.chat"],
                        ["-m", "mlx_lm.lora"],
                        ["-m", "mlx_lm.convert"],
                        ["-m", "mlx_vlm"],
                        ["-m", "mlx_vlm.server"],
                        ["-m", "mlx_vlm.generate"],
                    ]
                ),
            ],
            note: "High confidence: `mlx_lm` / `mlx_vlm` console scripts and `python -m mlx_lm.*`."
        ),
        AIToolRule(
            tool: AITool(id: "jan", name: "Jan", kind: .localModel),
            // Cortex backend inside `Jan.app` is covered by the bundle/parent chain; bare `cortex` is not matched globally.
            electronAppNames: ["Jan"],
            appBundles: ["Jan.app"],
            note: "Medium-high confidence: `Jan.app` and Helpers; not verified live on this Mac."
        ),
        AIToolRule(
            tool: AITool(id: "msty", name: "Msty", kind: .localModel),
            electronAppNames: ["Msty", "Msty Studio"],
            appBundles: ["Msty.app", "Msty Studio.app"],
            appBundlePrefixes: ["Msty"],
            note: "Medium-high confidence: `Msty.app` / `Msty Studio.app` and Helpers; not verified live on this Mac."
        ),
        AIToolRule(
            tool: AITool(id: "open-webui", name: "Open WebUI", kind: .localModel),
            // Covers native Python/uv runs. Docker-hosted Open WebUI runs inside the Linux VM and is not directly visible.
            exactNames: ["open-webui"],
            scriptMatches: [
                .init(
                    interpreters: ["python", "uvicorn", "gunicorn", "uv"],
                    scriptBasenames: ["open-webui"],
                    argPathComponentSequences: [["open_webui"], ["open-webui"]],
                    argTokenSequences: [
                        ["-m", "open_webui"],
                        ["open_webui.main:app"],
                    ]
                ),
            ],
            note: "High confidence for Python/`uv` installs; Docker-hosted instances are opaque inside Docker VM."
        ),
        AIToolRule(
            tool: AITool(id: "whisper-cpp", name: "whisper.cpp", kind: .localModel),
            exactNames: ["whisper-cli", "whisper-server", "whisper-stream", "whisper-cpp"],
            note: "High confidence: official whisper.cpp binaries (`whisper-cli`, `whisper-server`, `whisper-stream`)."
        ),
        AIToolRule(
            tool: AITool(id: "macwhisper", name: "MacWhisper", kind: .localModel),
            // Intentionally omits optional 2-letter CLI alias `mw` outside `MacWhisper.app` to avoid false positives.
            exactNames: ["MacWhisper"],
            appBundles: ["MacWhisper.app"],
            note: "High confidence: `MacWhisper.app` bundle and executable."
        ),
        AIToolRule(
            tool: AITool(id: "draw-things", name: "Draw Things", kind: .localModel),
            exactNames: ["Draw Things"],
            appBundles: ["Draw Things.app"],
            note: "High confidence: `Draw Things.app` native macOS app."
        ),
        AIToolRule(
            tool: AITool(id: "diffusionbee", name: "DiffusionBee", kind: .localModel),
            electronAppNames: ["DiffusionBee"],
            appBundles: ["DiffusionBee.app"],
            note: "High confidence: `DiffusionBee.app` and bundled helpers/python backend."
        ),
        AIToolRule(
            tool: AITool(id: "comfyui", name: "ComfyUI", kind: .localModel),
            exactNames: ["comfy-cli"],
            electronAppNames: ["ComfyUI"],
            appBundles: ["ComfyUI.app"],
            scriptMatches: [
                .init(
                    interpreters: ["python", "uv"],
                    scriptBasenames: ["comfy-cli"],
                    argPathComponentSequences: [["comfyui", "main.py"]],
                    argTokenSequences: [["-m", "comfy"]]
                ),
            ],
            note: "High confidence for `ComfyUI.app` and `python .../ComfyUI/main.py`."
        ),
        AIToolRule(
            tool: AITool(id: "apple-intelligence", name: "Apple Intelligence", kind: .localModel),
            // Only unambiguous on-device foundation-model / intelligence daemons are listed.
            // `modelmanagerd`, `ModelCatalogRuntime`, `IntelligencePlatformCore`, and
            // `IntelligencePlatformCompute` were observed running on macOS; `aned`/`aneuserd` and
            // legacy `Siri`/`biomed` are intentionally excluded because they serve non-LLM OS tasks.
            // Private daemon names may change across macOS releases.
            exactNames: [
                "modelmanagerd",
                "modelcatalogd",
                "generativeexperiencesd",
                "intelligenceplatformd",
                "intelligenceplatformcomputeservice",
            ],
            pathComponentSequences: [
                ["ModelCatalogRuntime.framework"],
                ["IntelligencePlatformCore.framework"],
                ["IntelligencePlatformCompute.framework"],
            ],
            note: "Medium confidence: verified `modelmanagerd` and private frameworks on macOS, but Apple private daemon names can change across OS releases."
        ),
    ]

    /// Groups processes into AI tools and sessions. Pure: same input always gives the same output.
    /// Tools are sorted by memory descending, and sessions within each tool are sorted the same way.
    static func group(_ processes: [ProcSample]) -> [AIToolUsage] {
        guard !processes.isEmpty else { return [] }

        // Deduplicate by pid (first occurrence wins) so no pid can ever appear twice.
        var byPid: [Int32: ProcSample] = [:]
        byPid.reserveCapacity(processes.count)
        var uniqueProcesses: [ProcSample] = []
        uniqueProcesses.reserveCapacity(processes.count)
        for sample in processes {
            if byPid[sample.pid] == nil {
                byPid[sample.pid] = sample
                uniqueProcesses.append(sample)
            }
        }

        // Direct rule match for each process.
        var directMatch: [Int32: AITool] = [:]
        var bundleMembers: [String: [(priority: Int, start: Date, pid: Int32)]] = [:]
        var entryIndices: [Int32: Int] = [:]
        for sample in uniqueProcesses {
            let executable = Executable(sample)
            let entry = interpreterEntry(executable.lowerNames, sample.args)
            if let rule = matchRule(for: sample, executable: executable, entry: entry) {
                if let entry { entryIndices[sample.pid] = entry.index }
                if let location = executable.location, executable.appRule?.tool == rule.tool {
                    bundleMembers[location.path, default: []].append(
                        (-location.mainPriority, sample.startTime, sample.pid)
                    )
                }
                directMatch[sample.pid] = rule.tool
            }
        }

        // Anchor every bundle member before walking parent links. Even a helper
        // parented to another copy of this app belongs to its own bundle, and
        // its ordinary descendants inherit that choice.
        var resolved: [Int32: Int32?] = [:]
        resolved.reserveCapacity(uniqueProcesses.count)
        for members in bundleMembers.values {
            guard let root = members.min(by: <) else { continue }
            for member in members { resolved[member.pid] = root.pid }
        }

        // Walk each parent link once, memoizing even unowned pids. Unwind from
        // parent to child so the nearest distinct tool starts its own session.
        var chain: [Int32] = []
        var visiting: Set<Int32> = []
        for sample in uniqueProcesses where resolved[sample.pid] == nil {
            var pid = sample.pid
            var owner: Int32?
            while let current = byPid[pid] {
                if let cached = resolved[pid] {
                    owner = cached
                    break
                }
                if !visiting.insert(pid).inserted {
                    // Break a cycle at its lowest directly matched pid, never
                    // at the arbitrary point where this traversal entered it.
                    let start = chain.firstIndex(of: pid)!
                    let cycle = chain[start...]
                    if let anchor = cycle.filter({ directMatch[$0] != nil }).min(),
                       let cut = cycle.firstIndex(of: anchor) {
                        chain.replaceSubrange(start..., with: cycle[(cut + 1)...] + cycle[...cut])
                    }
                    break
                }
                chain.append(pid)
                guard current.ppid > 0 else { break }
                pid = current.ppid
            }
            for child in chain.reversed() {
                if let tool = directMatch[child], owner.flatMap({ directMatch[$0] }) != tool {
                    owner = child
                }
                resolved.updateValue(owner, forKey: child)
                visiting.remove(child)
            }
            chain.removeAll(keepingCapacity: true)
        }

        var membersByRoot: [Int32: [ProcSample]] = [:]
        var toolByRoot: [Int32: AITool] = [:]
        for sample in uniqueProcesses {
            if let root = resolved[sample.pid] ?? nil {
                membersByRoot[root, default: []].append(sample)
                toolByRoot[root] = directMatch[root]
            }
        }

        // Group roots by tool.
        var rootsByTool: [String: (tool: AITool, roots: [Int32])] = [:]
        for (rootPid, tool) in toolByRoot {
            rootsByTool[tool.id, default: (tool, [])].roots.append(rootPid)
        }

        var usages: [AIToolUsage] = []
        usages.reserveCapacity(rootsByTool.count)

        for (_, entry) in rootsByTool {
            // Sort by startTime ascending first so fallback "Session N" numbers follow start order.
            let rootsByStart = entry.roots.sorted { a, b in
                let pa = byPid[a]!, pb = byPid[b]!
                if pa.startTime != pb.startTime { return pa.startTime < pb.startTime }
                return pa.pid < pb.pid
            }

            var sessions: [AISession] = []
            sessions.reserveCapacity(rootsByStart.count)

            for (idx, rootPid) in rootsByStart.enumerated() {
                guard let root = byPid[rootPid], let members = membersByRoot[rootPid] else { continue }
                let descendants = members
                    .filter { $0.pid != rootPid }
                    .sorted { a, b in
                        if a.startTime != b.startTime { return a.startTime < b.startTime }
                        return a.pid < b.pid
                    }
                let ordered = [root] + descendants
                let epoch = Int64(floor(root.startTime.timeIntervalSince1970))
                let sessionId = "\(root.pid)-\(epoch)"
                let title = deriveTitle(
                    tool: entry.tool,
                    root: root,
                    processes: ordered,
                    directMatch: directMatch,
                    entryIndices: entryIndices,
                    fallbackIndex: idx + 1
                )
                sessions.append(
                    AISession(
                        id: sessionId,
                        tool: entry.tool,
                        title: title,
                        rootPid: root.pid,
                        startTime: root.startTime,
                        processes: ordered
                    )
                )
            }

            // Sort sessions within the tool by memory descending (deterministic tie-breaks).
            sessions.sort { a, b in
                if a.memoryBytes != b.memoryBytes { return a.memoryBytes > b.memoryBytes }
                if a.cpuPercent != b.cpuPercent { return a.cpuPercent > b.cpuPercent }
                if a.startTime != b.startTime { return a.startTime < b.startTime }
                return a.rootPid < b.rootPid
            }

            usages.append(AIToolUsage(tool: entry.tool, sessions: sessions))
        }

        // Sort tools by memory descending (deterministic tie-breaks).
        usages.sort { a, b in
            if a.memoryBytes != b.memoryBytes { return a.memoryBytes > b.memoryBytes }
            if a.cpuPercent != b.cpuPercent { return a.cpuPercent > b.cpuPercent }
            return a.tool.id < b.tool.id
        }

        return usages
    }

    // MARK: - Rule Matching

    // Build the catalog indexes once. In particular, never split/lowercase the
    // entire argument list (which can include large prompts) for each rule.
    private static let exactRules = Dictionary(uniqueKeysWithValues:
        catalog.flatMap { rule in rule.exactNames.map { ($0, rule) } })
    private static let bundleRules = Dictionary(uniqueKeysWithValues:
        catalog.flatMap { rule in rule.appBundles.map { ($0.lowercased(), rule) } })
    private static let bundlePrefixes = catalog.flatMap { rule in
        rule.appBundlePrefixes.map { ($0.lowercased() + " ", rule) }
    }
    private static let electronRules = Dictionary(uniqueKeysWithValues:
        catalog.flatMap { rule in rule.electronAppNames.map { ($0, rule) } })
    private static let pathRules = catalog.flatMap { rule in
        rule.pathComponentSequences.map { ($0.map { $0.lowercased() }, rule) }
    }
    private static let scripts = catalog.flatMap { rule in
        rule.scriptMatches.map { (rule, $0) }
    }

    private struct AppLocation {
        let path: String
        let mainPriority: Int
    }

    private struct Executable {
        let names: [String]
        let lowerNames: [String]
        let path: [String]
        let appRule: AIToolRule?
        let location: AppLocation?

        init(_ sample: ProcSample) {
            // Split the executable path on the ASCII separator without walking
            // grapheme clusters for every process on the machine.
            let parts = sample.path.utf8.split(separator: UInt8(ascii: "/"))
            let name = sample.name.trimmingCharacters(in: .whitespacesAndNewlines)
            var candidates = name.isEmpty ? [] : [name]
            if let base = parts.last, !name.utf8.elementsEqual(base) {
                candidates.append(String(decoding: base, as: UTF8.self))
            }
            names = candidates
            lowerNames = candidates.map { $0.lowercased() }
            path = parts.map { String(decoding: $0, as: UTF8.self).lowercased() }
            guard let i = path.firstIndex(where: { $0.hasSuffix(".app") }) else {
                appRule = nil
                location = nil
                return
            }
            let component = path[i]
            appRule = bundleRules[component] ?? bundlePrefixes.first {
                component.hasPrefix($0.0) || component == $0.0.dropLast() + ".app"
            }?.1
            guard let appRule else {
                location = nil
                return
            }
            // A support executable can also live directly in Contents/MacOS.
            // Only prefer a known main name, then fall back to the oldest member.
            var priority = 0
            if path.count == i + 4, path[i + 1] == "contents", path[i + 2] == "macos", let base = path.last {
                let expected = appRule.tool.id == "claude-duet" ? "aibo" : String(component.dropLast(4))
                if base == expected {
                    priority = 2
                } else if appRule.electronAppNames.contains(where: { $0.lowercased() == base }) {
                    priority = 1
                }
            }
            // Preserve case and volume, including on case-sensitive filesystems.
            location = AppLocation(path: String(sample.path[..<parts[i].endIndex]), mainPriority: priority)
        }
    }

    static func matchRule(for sample: ProcSample) -> AIToolRule? {
        let exe = Executable(sample)
        return matchRule(for: sample, executable: exe, entry: interpreterEntry(exe.lowerNames, sample.args))
    }

    private static func matchRule(for sample: ProcSample, executable exe: Executable, entry: Entry?) -> AIToolRule? {
        let app = exe.appRule
        if isNativeClaude(exe.path) { return exactRules["claude"] }

        // Independent CLI and language-server entry points may run inside an
        // editor's bundle. Desktop display names never override the host app.
        if let entry, let rule = scriptRule(entry, args: sample.args) {
            return rule
        }
        for name in exe.names {
            guard let rule = exactRules[name] else { continue }
            if let app, app.tool != rule.tool, !rule.appBundles.isEmpty,
               rule.electronAppNames.contains(name) || rule.appBundles.contains(name + ".app") {
                continue
            }
            if corroborated(name, path: exe.path, arguments: sample.args.dropFirst()) {
                return rule
            }
        }
        for (sequence, rule) in pathRules where containsSequence(exe.path, sequence) {
            return rule
        }
        if let app { return app }
        for name in exe.names {
            if let rule = electronRules[name] { return rule }
            if let range = name.range(of: " Helper") {
                let variant = name[range.upperBound...]
                if variant.isEmpty || (variant.hasPrefix(" (") && variant.hasSuffix(")")) {
                    return electronRules[String(name[..<range.lowerBound])]
                }
            }
        }
        return nil
    }

    private static func isNativeClaude(_ path: [String]) -> Bool {
        guard path.count >= 3, path[path.count - 3] == "claude", path[path.count - 2] == "versions",
              let version = path.last else { return false }
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 3 && parts.allSatisfy { !$0.isEmpty && $0.allSatisfy { $0.isASCII && $0.isNumber } }
    }

    private struct Evidence {
        var packages: [String]
        var paths: [[String]]
        var commands: Set<String> = []
        var options: Set<String> = []
    }

    // A short executable name by itself is ambiguous. Keep install markers
    // component-based and commands anchored at the actual CLI entry point.
    private static let evidence: [String: Evidence] = [
        "claude": Evidence(packages: ["claude-code"],
            paths: [[".local", "share", "claude"], [".claude", "local"], ["@anthropic-ai", "claude-code"]],
            commands: ["mcp", "agents", "doctor", "setup-token"],
            options: ["--cwd", "-C", "--add-dir", "--permission-mode", "--dangerously-skip-permissions",
                      "--allowedTools", "--output-format", "--print", "-p", "--resume", "--continue"]),
        "gemini": Evidence(packages: ["gemini-cli"], paths: [["@google", "gemini-cli"], [".gemini", "bin"]],
            commands: ["mcp", "extensions"], options: ["--include-directories", "--approval-mode", "--yolo",
                                                       "--prompt-interactive", "--prompt", "-p"]),
        "copilot": Evidence(packages: ["copilot-cli", "github-copilot-cli", "copilot"],
            paths: [["@github", "copilot"], [".copilot", "bin"]],
            options: ["--allow-all-tools", "--allow-tool", "--deny-tool", "--add-dir", "--prompt", "-p", "--acp"]),
        "goose": Evidence(packages: ["block-goose-cli", "goose-cli", "block-goose"], paths: [[".goose", "bin"], ["block", "goose"]],
            commands: ["session", "run", "configure", "recipes", "acp"], options: ["--recipe", "--with-extension"]),
        "amp": Evidence(packages: ["ampcode", "amp-cli"], paths: [[".amp", "bin"], ["@sourcegraph", "amp"], ["@ampcode", "cli"]],
            commands: ["threads", "mcp", "tools"], options: ["--execute", "-x", "--dangerously-allow-all", "--stream-json"]),
        "lms": Evidence(packages: ["lm-studio", "lmstudio"], paths: [[".lmstudio", "bin"], [".cache", "lm-studio", "bin"]],
            commands: ["load", "unload", "server", "get", "chat", "daemon", "runtime"]),
        "kiro": Evidence(packages: ["kiro", "kiro-cli"], paths: [[".kiro", "bin"]],
            commands: ["chat", "agent", "mcp"], options: ["--trust-all-tools", "--trust-tools", "--no-interactive"]),
    ]

    private static func corroborated(_ name: String, path: [String], arguments: ArraySlice<String>) -> Bool {
        guard let hints = evidence[name] else { return true }
        // Homebrew links on Intel and Apple Silicon and Claude's native launcher.
        if name == "claude", path == ["usr", "local", "bin", name] || path == ["opt", "homebrew", "bin", name]
            || path.suffix(3) == [".local", "bin", name] { return true }
        for i in path.indices where path[i] == "cellar" || path[i] == "caskroom" {
            if i + 1 < path.count, hints.packages.contains(path[i + 1]) { return true }
        }
        if hints.paths.contains(where: { containsSequence(path, $0) }) { return true }
        if let command = arguments.first, hints.commands.contains(command) { return true }
        for arg in arguments {
            guard arg != "--", arg.hasPrefix("-") else { break }
            let option = arg.prefix { $0 != "=" }
            if hints.options.contains(String(option)) { return true }
        }
        return false
    }

    private struct Entry {
        let interpreter: String
        let index: Int
        let module: Bool
    }

    private static let interpreterValues: [String: Set<String>] = [
        "python": ["-W", "-X", "--check-hash-based-pycs"],
        "node": ["-r", "--require", "--import", "--loader", "--experimental-loader", "--conditions",
                 "--env-file", "--inspect-port", "--title"],
        "uv": ["--directory", "--project", "--python", "--from", "--with", "--with-requirements",
               "--env-file", "--config-file", "--index", "--index-url", "--package", "--extra", "--group"],
        "uvicorn": ["--app-dir", "--host", "--port", "--workers"],
        "gunicorn": ["--bind", "-b", "--workers", "-w"],
    ]

    // Resolve exactly one entry point. Once a script/module/command starts,
    // none of its arguments can supply another interpreter match.
    private static func interpreterEntry(_ names: [String], _ args: [String]) -> Entry? {
        guard args.count > 1 else { return nil }
        for name in names {
            let kind: String
            switch name {
            case "node", "nodejs", "bun", "deno": kind = "node"
            case "uv", "uvx": kind = "uv"
            case "code helper", "code helper (plugin)", "electron", "uvicorn", "gunicorn": kind = name
            default:
                guard isPythonExecutable(name) else { continue }
                kind = "python"
            }
            var needsRun = name == "uv" && lastPathComponent(args[0]) != "uvx"
            var i = 1
            while i < args.count {
                let arg = args[i]
                if arg == "--" {
                    guard !needsRun, i + 1 < args.count else { return nil }
                    return Entry(interpreter: kind, index: i + 1, module: false)
                }
                if (kind == "python" || (kind == "uv" && !needsRun)) && arg == "-m" {
                    guard i + 1 < args.count else { return nil }
                    return Entry(interpreter: kind, index: i + 1, module: true)
                }
                if arg == "-" || (kind == "python" && arg.hasPrefix("-c")) ||
                    (kind == "node" && (arg == "-e" || arg == "-p" || arg == "--eval" || arg == "--print" ||
                        arg.hasPrefix("--eval=") || arg.hasPrefix("--print="))) { return nil }
                if arg.hasPrefix("-") {
                    i += interpreterValues[kind]?.contains(arg) == true ? 2 : 1
                    continue
                }
                if needsRun {
                    guard arg == "run" else { return nil }
                    needsRun = false
                    i += 1
                    continue
                }
                return Entry(interpreter: kind, index: i, module: false)
            }
            return nil
        }
        return nil
    }

    private static func scriptRule(_ entry: Entry, args: [String]) -> AIToolRule? {
        let value = args[entry.index]
        let parts = splitPathComponents(value)
        guard let base = parts.last else { return nil }
        let path = parts.map { $0.lowercased() }
        let token = value.lowercased()
        for (rule, script) in scripts where script.interpreters.contains(entry.interpreter) {
            if entry.module {
                if script.argTokenSequences.contains(["-m", token]) { return rule }
                continue
            }
            if script.scriptBasenames.contains(base),
               corroborated(base, path: path, arguments: args.dropFirst(entry.index + 1)) { return rule }
            if script.argPathComponentSequences.contains(where: { containsSequence(path, $0) }) { return rule }
            for prefix in script.scriptPathComponentPrefixes {
                if path.contains(where: { $0 == prefix || $0.hasPrefix(prefix + "-") || $0.hasPrefix(prefix + ".") }) {
                    return rule
                }
            }
            if script.argTokenSequences.contains([token]) ||
                (entry.interpreter == "uv" && script.argTokenSequences.contains(["run", token])) { return rule }
        }
        return nil
    }

    private static func isPythonExecutable(_ lowerName: String) -> Bool {
        if lowerName == "python" || lowerName == "python3" || lowerName == "pypy3" {
            return true
        }
        guard lowerName.hasPrefix("python") else { return false }
        let suffix = lowerName.dropFirst("python".count)
        guard !suffix.isEmpty, suffix.first?.isNumber == true else { return false }
        return suffix.allSatisfy { $0.isNumber || $0 == "." }
    }

    // MARK: - Title Derivation

    private static func deriveTitle(
        tool: AITool,
        root: ProcSample,
        processes: [ProcSample],
        directMatch: [Int32: AITool],
        entryIndices: [Int32: Int],
        fallbackIndex: Int
    ) -> String {
        if let project = projectName(root.cwd) { return project }
        for child in processes.dropFirst() where child.ppid == root.pid && directMatch[child.pid] == tool {
            if let project = projectName(child.cwd) { return project }
        }

        // Only the root and same-tool model runners may supply argument labels.
        for proc in processes {
            let isRoot = proc.pid == root.pid
            if !isRoot && (tool.kind != .localModel || directMatch[proc.pid] != tool) { continue }
            let start = (entryIndices[proc.pid] ?? 0) + 1
            let args = proc.args.prefix { $0 != "--" }.dropFirst(start)
            if let label = titleCandidate(tool, args: args, allowFolder: isRoot) { return label }
        }
        return "Session \(fallbackIndex)"
    }

    private static let genericFolders: Set<String> = [
        "src", "app", "build", "dist", "bin", "tmp", "temp", "desktop", "documents", "downloads",
    ]

    private static func opaqueFolder(_ name: Substring) -> Bool {
        if name.allSatisfy(\.isNumber) || (name.count >= 32 && name.allSatisfy(\.isHexDigit)) { return true }
        guard let dash = name.firstIndex(of: "-") else { return false }
        if name.utf8.count == 36 && UUID(uuidString: String(name)) != nil { return true }
        // Short tool prefixes such as t3 can precede multiple hex segments.
        let prefix = name[..<dash]
        guard (1...8).contains(prefix.count), prefix.allSatisfy({ $0.isLetter || $0.isNumber }) else { return false }
        let segments = name[name.index(after: dash)...].split(separator: "-", omittingEmptySubsequences: false)
        return (segments.first?.count ?? 0) >= 8 && segments.allSatisfy { !$0.isEmpty && $0.allSatisfy(\.isHexDigit) }
    }

    /// Work only with the supplied path. Never resolve symlinks or expand a home directory.
    private static func projectName(_ cwd: String) -> String? {
        guard cwd.hasPrefix("/"), cwd != "/", !cwd.contains(where: \.isNewline) else { return nil }
        let parts = cwd.split(separator: "/")
        guard let first = parts.first?.lowercased(),
              !["system", "usr", "var", "tmp", "library"].contains(first),
              !(first == "private" && parts.dropFirst().first?.lowercased() == "var"),
              !parts.contains(where: { $0.lowercased().hasSuffix(".app") }) else { return nil }

        // Never walk back into /Users/<name>, including for hidden worktree paths.
        let projectStart = first == "users" ? 2 : 0
        var index = parts.count - 1
        if let marker = parts.lastIndex(where: { $0 == "worktrees" || $0 == ".worktrees" }) {
            if parts[marker] == ".worktrees" {
                index = marker - 1
            } else if marker > 0 && [".claude", ".git"].contains(parts[marker - 1]) {
                // These layouts name the checkout after the branch, even when readable.
                index = marker - 2
            } else if marker + 1 < parts.count && !opaqueFolder(parts[marker + 1]) {
                index = marker + 1
            } else {
                index = marker - 1
                if index >= projectStart && parts[index].hasPrefix(".") { index -= 1 }
            }
        }

        while index >= projectStart && opaqueFolder(parts[index]) { index -= 1 }
        guard index >= projectStart else { return nil }
        func generic(_ component: Substring) -> Bool {
            component.hasPrefix(".") || genericFolders.contains(component.lowercased())
        }
        if generic(parts[index]) {
            index -= 1
            guard index >= projectStart, !generic(parts[index]), !opaqueFolder(parts[index]) else { return nil }
        }
        return safeLabel(String(parts[index]), fromCwd: true)
    }

    private static let directoryFlags: Set<String> = [
        "--cwd", "-C", "--chdir", "--workdir", "--working-dir", "--working-directory",
        "--directory", "--dir", "--add-dir", "--project", "--project-dir", "--workspace",
        "--folder-uri",
    ]

    private static let otherValueFlags: Set<String> = [
        "--append-system-prompt", "--prompt-interactive", "--message", "--execute", "-x",
        "-p", "--prompt", "--system-prompt", "-f", "--file", "--config", "--settings",
        "--output", "-o", "--log", "--log-file", "--port", "--host", "--bind",
        "--ctx-size", "--batch-size", "--threads", "-t", "--max-tokens", "--temp",
        "--resume", "--session-id", "--permission-mode", "--output-format", "--input-format",
    ]

    private static let fileExtensions: Set<String> = [
        "js", "mjs", "cjs", "ts", "tsx", "jsx", "py", "pyc", "sh", "zsh", "bash", "rb", "pl",
        "gguf", "bin", "safetensors", "pt", "pth", "onnx", "mlmodel", "mlmodelc",
        "json", "jsonl", "yaml", "yml", "toml", "ini", "cfg", "conf", "env",
        "md", "txt", "log", "csv", "xml", "html", "css", "sql", "db", "sqlite",
        "wav", "mp3", "m4a", "flac", "ogg", "mp4", "mov", "png", "jpg", "jpeg", "webp",
        "app", "dylib", "so", "node", "exe", "dmg", "zip", "tar", "gz", "sock", "pid",
        "swift", "rs", "go", "c", "cc", "cpp", "h", "hpp", "java", "kt",
    ]

    private static let ignoredPathPrefixes: [String] = [
        "/applications/", "/system/", "/usr/", "/opt/", "/library/", "/bin/", "/sbin/",
        "/var/", "/etc/", "/dev/", "/private/",
    ]

    private static let ignoredPathComponents: Set<String> = [
        "node_modules", "contents", ".local", ".nvm", ".npm", ".cargo", ".pyenv",
        ".ollama", ".vscode", ".cursor", ".claude", ".codex", ".t3", ".cache",
        "site-packages", "dist-packages", "homebrew",
    ]

    private static func titleCandidate(_ tool: AITool, args: ArraySlice<String>, allowFolder: Bool) -> String? {
        guard let first = args.first else { return nil }

        // The model is followed by arbitrary prompt text. Never inspect that
        // text, even when a token looks like an option or a model file.
        if tool.id == "ollama", ["run", "pull", "show", "create"].contains(first) {
            var rest = args.dropFirst()
            while let option = rest.first, option.hasPrefix("-") {
                switch option {
                case "--verbose", "--nowordwrap", "--insecure": rest = rest.dropFirst()
                case "--format", "--keepalive": rest = rest.dropFirst(2)
                case "--think": rest = rest.dropFirst()
                case _ where option.hasPrefix("--think="): rest = rest.dropFirst()
                default: return nil
                }
            }
            return rest.first.flatMap(sanitizeModelLabel)
        }

        if tool.id == "lm-studio", first == "load" {
            return args.dropFirst().first.flatMap(sanitizeModelLabel)
        }

        var model: String?
        var i = args.startIndex
        while i < args.endIndex {
            let arg = args[i]
            i += 1
            guard arg.hasPrefix("-") else { continue }
            let eq = arg.firstIndex(of: "=")
            let flag = eq.map { String(arg[..<$0]) } ?? arg
            let directory = directoryFlags.contains(flag) ||
                (tool.id == "gemini-cli" && flag == "--include-directories")
            let modelFlag = longModelFlags.contains(flag) || shortModelFlags.contains(flag)
            guard directory || modelFlag || otherValueFlags.contains(flag) else { continue }

            let value: String
            if let eq {
                value = String(arg[arg.index(after: eq)...])
            } else {
                guard i < args.endIndex else { break }
                value = args[i]
                i += 1
            }
            if directory && allowFolder, let folder = sanitizeFolderLabel(value) { return folder }
            if modelFlag && tool.kind == .localModel, model == nil || longModelFlags.contains(flag),
               let label = sanitizeModelLabel(value) { model = label }
        }

        // OpenCode's default command and the Codex app launcher accept a
        // project here. The plain Codex CLI takes a prompt in that position.
        if allowFolder {
            let candidate: String?
            switch tool.id {
            case "opencode": candidate = first
            case "codex" where first == "app": candidate = args.dropFirst().first
            default: candidate = nil
            }
            if let candidate, looksLikeProjectFolder(candidate) {
                return sanitizeFolderLabel(candidate)
            }
        }
        return model
    }

    private static func looksLikeProjectFolder(_ raw: String) -> Bool {
        guard raw.hasPrefix("/") || raw.hasPrefix("~/") || raw.hasPrefix("./") else { return false }
        let value = raw.removingPercentEncoding ?? raw
        guard !value.contains(where: \.isWhitespace) else { return false }
        let lower = value.lowercased()
        for prefix in ignoredPathPrefixes where lower.hasPrefix(prefix) {
            return false
        }
        let comps = splitPathComponents(value)
        guard !comps.isEmpty else { return false }
        for comp in comps where ignoredPathComponents.contains(comp.lowercased()) {
            return false
        }
        guard let last = comps.last else { return false }
        if let dot = last.lastIndex(of: "."), dot != last.startIndex {
            let ext = String(last[last.index(after: dot)...]).lowercased()
            if fileExtensions.contains(ext) {
                return false
            }
        }
        return true
    }

    private static func sanitizeFolderLabel(_ raw: String) -> String? {
        var value = raw.removingPercentEncoding ?? raw
        guard !value.contains(where: \.isNewline) else { return nil }
        value = value.trimmingCharacters(in: .whitespaces)
        if value.hasPrefix("file://") { value.removeFirst("file://".count) }
        guard !value.hasPrefix("-") else { return nil }
        return safeLabel(lastPathComponent(value))
    }

    private static let longModelFlags: Set<String> = [
        "--model", "--hf-repo", "--model-path", "--checkpoint", "--ckpt",
    ]

    private static let shortModelFlags: Set<String> = [
        "-m", "-hf",
    ]

    private static let modelExtensions: Set<String> = [
        "gguf", "safetensors", "bin", "mlmodelc", "mlmodel", "pt", "pth", "onnx",
    ]

    private static func sanitizeModelLabel(_ raw: String) -> String? {
        guard !raw.contains(where: \.isNewline) else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        guard !trimmed.hasPrefix("-") else { return nil }
        var name = lastPathComponent(trimmed)
        if let dot = name.lastIndex(of: "."), dot != name.startIndex,
           modelExtensions.contains(name[name.index(after: dot)...].lowercased()) {
            name = String(name[..<dot])
        }
        return safeLabel(name)
    }

    private static func safeLabel(_ candidate: String, fromCwd: Bool = false) -> String? {
        let label = candidate.trimmingCharacters(in: .whitespaces)
        guard !label.isEmpty, label != ".", label != "..", label != "~",
              !label.hasPrefix("-"), !label.contains("/"), !label.contains(where: \.isNewline),
              (fromCwd || label.count <= 40), label.split(whereSeparator: \.isWhitespace).count <= (fromCwd ? 4 : 3),
              !label.lowercased().hasPrefix("sha256-"),
              !(label.count >= 32 && label.allSatisfy(\.isHexDigit)) else { return nil }
        guard fromCwd && label.count > 40 else { return label }
        return String(label.prefix(20)) + "…" + label.suffix(19)
    }

    // MARK: - Path & Sequence Helpers

    private static func splitPathComponents(_ path: String) -> [String] {
        path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
    }

    private static func lastPathComponent(_ path: String) -> String {
        let parts = path.split(separator: "/", omittingEmptySubsequences: true)
        return parts.last.map(String.init) ?? ""
    }

    private static func containsSequence(_ haystack: [String], _ needle: [String]) -> Bool {
        guard !needle.isEmpty, haystack.count >= needle.count else { return false }
        let limit = haystack.count - needle.count
        for start in 0...limit {
            var matched = true
            for offset in 0..<needle.count {
                if haystack[start + offset] != needle[offset] {
                    matched = false
                    break
                }
            }
            if matched { return true }
        }
        return false
    }
}

// MARK: - Readable Probe Output

/// Formats grouped AI tool usage as readable text: one line per tool and an indented line per
/// session with process count, CPU, and memory.
func aiClassifierProbe(_ processes: [ProcSample]) -> String {
    let usages = AIClassifier.group(processes)
    guard !usages.isEmpty else { return "No AI tools running." }

    func fmtBytes(_ bytes: UInt64) -> String {
        let d = Double(bytes)
        let gib = 1024.0 * 1024.0 * 1024.0
        let mib = 1024.0 * 1024.0
        let kib = 1024.0
        if d >= gib { return String(format: "%.2f GB", d / gib) }
        if d >= mib { return String(format: "%.1f MB", d / mib) }
        if d >= kib { return String(format: "%.0f KB", d / kib) }
        return "\(bytes) B"
    }

    func fmtCPU(_ cpu: Double) -> String {
        String(format: "%.1f%% CPU", cpu)
    }

    func plural(_ count: Int, _ singular: String) -> String {
        "\(count) \(singular)\(count == 1 ? "" : "s")"
    }

    var lines: [String] = []
    for usage in usages {
        lines.append(
            "\(usage.tool.name) [\(usage.tool.kind.rawValue)] — \(plural(usage.sessions.count, "session")), \(plural(usage.processCount, "proc")), \(fmtCPU(usage.cpuPercent)), \(fmtBytes(usage.memoryBytes))"
        )
        for session in usage.sessions {
            lines.append(
                "  \(session.title) (pid \(session.rootPid)) — \(plural(session.processes.count, "proc")), \(fmtCPU(session.cpuPercent)), \(fmtBytes(session.memoryBytes))"
            )
        }
    }
    return lines.joined(separator: "\n")
}

// MARK: - Self-Test

/// Exercises `AIClassifier` with synthetic process trees. Pure: reads no files, clock, or OS state.
func aiClassifierSelfTest() -> Bool {
    var failures = 0
    func check(_ name: String, _ ok: Bool) {
        print((ok ? "PASS  " : "FAIL  ") + name)
        if !ok { failures += 1 }
    }

    let t0 = Date(timeIntervalSince1970: 1_700_000_000)
    let mb: UInt64 = 1024 * 1024
    let gb: UInt64 = 1024 * mb

    func proc(
        _ pid: Int32,
        ppid: Int32 = 1,
        name: String,
        path: String = "",
        args: [String] = [],
        cwd: String = "",
        dt: TimeInterval = 0,
        cpu: Double = 0,
        mem: UInt64 = 0,
        powerW: Double = 0,
        gpu: Double = 0
    ) -> ProcSample {
        ProcSample(
            pid: pid,
            ppid: ppid,
            name: name,
            path: path,
            args: args,
            cwd: cwd,
            startTime: t0.addingTimeInterval(dt),
            cpuPercent: cpu,
            memoryBytes: mem,
            energyNanojoules: 0,
            powerW: powerW,
            gpuShare: gpu
        )
    }

    func noDuplicatePids(_ usages: [AIToolUsage]) -> Bool {
        var seen: Set<Int32> = []
        for u in usages {
            for s in u.sessions {
                for p in s.processes {
                    if !seen.insert(p.pid).inserted { return false }
                }
            }
        }
        return true
    }

    // 1. Empty input -> empty output.
    let empty = AIClassifier.group([])
    check("empty input gives empty output", empty.isEmpty)
    check("empty input has no duplicate pids", noDuplicatePids(empty))

    // 2. Claude Code session with zsh -> python -> 3 pytest workers = 1 session of 6 procs with summed CPU & mem.
    let claudeTree: [ProcSample] = [
        proc(100, ppid: 50, name: "claude", path: "/Users/dev/.local/bin/claude",
             args: ["claude", "--cwd", "/Users/dev/projects/ai-watch"], dt: 10, cpu: 15.0, mem: 500 * mb, powerW: 2.0),
        proc(101, ppid: 100, name: "zsh", path: "/bin/zsh", args: ["zsh", "-c", "pytest"],
             dt: 11, cpu: 1.0, mem: 10 * mb, powerW: 0.1),
        proc(102, ppid: 101, name: "python3", path: "/Users/dev/.venv/bin/python3", args: ["python3", "-m", "pytest"],
             dt: 12, cpu: 24.0, mem: 2 * gb, powerW: 4.0),
        proc(103, ppid: 102, name: "python3", path: "/Users/dev/.venv/bin/python3", args: ["python3", "worker"],
             dt: 13, cpu: 35.0, mem: 2 * gb, powerW: 5.0),
        proc(104, ppid: 102, name: "python3", path: "/Users/dev/.venv/bin/python3", args: ["python3", "worker"],
             dt: 14, cpu: 35.0, mem: 2 * gb, powerW: 5.0),
        proc(105, ppid: 102, name: "python3", path: "/Users/dev/.venv/bin/python3", args: ["python3", "worker"],
             dt: 15, cpu: 30.0, mem: 2 * gb, powerW: 4.5),
    ]
    let claudeRes = AIClassifier.group(claudeTree)
    let expectedMem = 500 * mb + 10 * mb + 8 * gb
    check("claude tree produces one tool and one session",
          claudeRes.count == 1 && claudeRes[0].tool.id == "claude-code" && claudeRes[0].sessions.count == 1)
    check("claude tree groups all 6 processes with root first",
          claudeRes.first?.sessions.first?.processes.count == 6 &&
          claudeRes.first?.sessions.first?.processes.first?.pid == 100)
    check("claude tree sums CPU and memory",
          abs((claudeRes.first?.sessions.first?.cpuPercent ?? 0) - 140.0) < 0.001 &&
          claudeRes.first?.sessions.first?.memoryBytes == expectedMem)
    check("claude session id is <rootPid>-<rootStartEpoch>",
          claudeRes.first?.sessions.first?.id == "100-1700000010")
    check("claude session title uses last component of the working directory",
          claudeRes.first?.sessions.first?.title == "ai-watch")
    check("claude tree has no duplicate pids", noDuplicatePids(claudeRes))

    // 3. Two separate Claude Code roots -> two sessions, numbered by start time, sorted by memory.
    let twoClaudes: [ProcSample] = [
        proc(200, ppid: 50, name: "claude", path: "/usr/local/bin/claude", dt: 100, cpu: 10, mem: 200 * mb),
        proc(201, ppid: 51, name: "claude", path: "/usr/local/bin/claude", dt: 200, cpu: 20, mem: 900 * mb),
    ]
    let twoRes = AIClassifier.group(twoClaudes)
    check("two Claude Code roots produce two sessions",
          twoRes.count == 1 && twoRes[0].sessions.count == 2)
    check("sessions ordered by memory descending while fallback titles follow start time",
          twoRes.first?.sessions.map(\.rootPid) == [201, 200] &&
          twoRes.first?.sessions.map(\.title) == ["Session 2", "Session 1"])
    check("two Claude roots have no duplicate pids", noDuplicatePids(twoRes))

    // 4. Electron app with 6 Helper processes -> one session (plus detached crashpad coalescing).
    let electronTree: [ProcSample] = [
        proc(300, ppid: 1, name: "Claude", path: "/Applications/Claude.app/Contents/MacOS/Claude",
             dt: 1, cpu: 5, mem: 300 * mb),
        proc(301, ppid: 300, name: "Claude Helper",
             path: "/Applications/Claude.app/Contents/Frameworks/Claude Helper.app/Contents/MacOS/Claude Helper",
             dt: 2, cpu: 2, mem: 100 * mb),
        proc(302, ppid: 300, name: "Claude Helper (Renderer)",
             path: "/Applications/Claude.app/Contents/Frameworks/Claude Helper (Renderer).app/Contents/MacOS/Claude Helper (Renderer)",
             dt: 3, cpu: 12, mem: 450 * mb),
        proc(303, ppid: 300, name: "Claude Helper (GPU)",
             path: "/Applications/Claude.app/Contents/Frameworks/Claude Helper (GPU).app/Contents/MacOS/Claude Helper (GPU)",
             dt: 4, cpu: 8, mem: 250 * mb),
        proc(304, ppid: 300, name: "Claude Helper (Plugin)",
             path: "/Applications/Claude.app/Contents/Frameworks/Claude Helper (Plugin).app/Contents/MacOS/Claude Helper (Plugin)",
             dt: 5, cpu: 1, mem: 80 * mb),
        proc(305, ppid: 302, name: "Claude Helper (Renderer)",
             path: "/Applications/Claude.app/Contents/Frameworks/Claude Helper (Renderer).app/Contents/MacOS/Claude Helper (Renderer)",
             dt: 6, cpu: 3, mem: 150 * mb),
        proc(306, ppid: 300, name: "Claude Helper (Alerts)",
             path: "/Applications/Claude.app/Contents/Frameworks/Claude Helper (Alerts).app/Contents/MacOS/Claude Helper (Alerts)",
             dt: 7, cpu: 0.5, mem: 40 * mb),
        proc(307, ppid: 1, name: "chrome_crashpad_handler",
             path: "/Applications/Claude.app/Contents/Frameworks/Electron Framework.framework/Versions/A/Helpers/chrome_crashpad_handler",
             dt: 8, cpu: 0, mem: 5 * mb),
    ]
    let electronRes = AIClassifier.group(electronTree)
    check("Electron app with 6 helpers + detached crashpad is one session",
          electronRes.count == 1 &&
          electronRes[0].tool.id == "claude-desktop" &&
          electronRes[0].sessions.count == 1 &&
          electronRes[0].sessions[0].processes.count == 8)
    check("Electron tree has no duplicate pids", noDuplicatePids(electronRes))

    // 5. `claude` CLI spawned by T3 Code app is a Claude Code session and NOT counted under T3 Code.
    let nestedTree: [ProcSample] = [
        proc(400, ppid: 1, name: "T3 Code (Beta)",
             path: "/Applications/T3 Code (Beta).app/Contents/MacOS/T3 Code (Beta)",
             dt: 1, cpu: 4, mem: 400 * mb),
        proc(401, ppid: 400, name: "T3 Code (Beta) Helper (Renderer)",
             path: "/Applications/T3 Code (Beta).app/Contents/Frameworks/T3 Code (Beta) Helper (Renderer).app/Contents/MacOS/T3 Code (Beta) Helper (Renderer)",
             dt: 2, cpu: 6, mem: 300 * mb),
        proc(402, ppid: 400, name: "T3",
             path: "/Applications/T3 Code (Beta).app/Contents/MacOS/T3 Code (Beta)",
             dt: 3, cpu: 2, mem: 100 * mb),
        proc(403, ppid: 402, name: "zsh", path: "/bin/zsh", dt: 4, cpu: 0.5, mem: 10 * mb),
        proc(404, ppid: 402, name: "claude", path: "/Users/dev/.local/bin/claude",
             args: ["claude", "-C", "/Users/dev/repos/billing"], dt: 5, cpu: 25, mem: 600 * mb),
        proc(405, ppid: 404, name: "swift", path: "/usr/bin/swift",
             args: ["swift", "test"], dt: 6, cpu: 120, mem: 1 * gb),
    ]
    let nestedRes = AIClassifier.group(nestedTree)
    let nestedClaude = nestedRes.first { $0.tool.id == "claude-code" }
    let nestedT3 = nestedRes.first { $0.tool.id == "t3-code" }
    check("claude spawned by T3 Code is a Claude Code session (with its swift child)",
          nestedClaude?.sessions.count == 1 &&
          nestedClaude?.sessions[0].rootPid == 404 &&
          nestedClaude?.sessions[0].processes.map(\.pid) == [404, 405] &&
          nestedClaude?.sessions[0].title == "billing")
    check("T3 Code does not double-count claude or swift",
          nestedT3?.sessions.count == 1 &&
          nestedT3?.processCount == 4 &&
          !(nestedT3?.sessions[0].processes.contains { $0.pid == 404 || $0.pid == 405 } ?? true))
    check("tools are ordered by memory descending (Claude Code > T3 Code)",
          nestedRes.map(\.tool.id) == ["claude-code", "t3-code"])
    check("nested T3/Claude tree has no duplicate pids", noDuplicatePids(nestedRes))

    // 6. Ollama server + runner is one session titled with the model when model is in argv.
    let ollamaTree: [ProcSample] = [
        proc(500, ppid: 1, name: "ollama", path: "/opt/homebrew/bin/ollama",
             args: ["ollama", "serve"], dt: 1, cpu: 1, mem: 50 * mb),
        proc(501, ppid: 500, name: "ollama", path: "/opt/homebrew/bin/ollama",
             args: ["ollama", "runner", "--model", "llama3:8b", "--port", "51234"],
             dt: 2, cpu: 180, mem: 5 * gb),
    ]
    let ollamaRes = AIClassifier.group(ollamaTree)
    check("Ollama server + runner is one session titled with runner's model",
          ollamaRes.count == 1 &&
          ollamaRes[0].tool.id == "ollama" &&
          ollamaRes[0].sessions.count == 1 &&
          ollamaRes[0].sessions[0].processes.count == 2 &&
          ollamaRes[0].sessions[0].title == "llama3:8b")
    check("Ollama tree has no duplicate pids", noDuplicatePids(ollamaRes))

    // 7. Model title from `.gguf` and `ollama run` and `mlx_lm.server` (never full paths).
    let modelTrees: [ProcSample] = [
        proc(600, ppid: 50, name: "llama-server", path: "/opt/homebrew/bin/llama-server",
             args: ["llama-server", "-m", "/Users/dev/models/Qwen2.5-14B-Instruct.Q4_K_M.gguf"],
             dt: 1, cpu: 90, mem: 8 * gb),
        proc(601, ppid: 51, name: "ollama", path: "/opt/homebrew/bin/ollama",
             args: ["ollama", "run", "llama3"], dt: 2, cpu: 2, mem: 30 * mb),
        proc(602, ppid: 52, name: "python3", path: "/Users/dev/.venv/bin/python3",
             args: ["python3", "-m", "mlx_lm.server", "--model", "mlx-community/Llama-3.2-3B-Instruct-4bit"],
             dt: 3, cpu: 60, mem: 3 * gb),
        proc(603, ppid: 53, name: "node", path: "/opt/homebrew/bin/node",
             args: ["node", "/opt/homebrew/lib/node_modules/@anthropic-ai/claude-code/cli.js", "--add-dir", "/Users/dev/work/backend"],
             dt: 4, cpu: 15, mem: 400 * mb),
    ]
    let modelRes = AIClassifier.group(modelTrees)
    check("llama-server extracts model name from .gguf without path",
          modelRes.first { $0.tool.id == "llama-cpp" }?.sessions.first?.title == "Qwen2.5-14B-Instruct.Q4_K_M")
    check("Ollama extracts the requested model name",
          modelRes.first { $0.tool.id == "ollama" }?.sessions.first?.title == "llama3")
    check("Python module matches MLX and extracts short model name",
          modelRes.first { $0.tool.id == "mlx" }?.sessions.first?.title == "Llama-3.2-3B-Instruct-4bit")
    check("Node wrapper matches Claude Code with folder title",
          modelRes.first { $0.tool.id == "claude-code" }?.sessions.first?.title == "backend")
    check("all derived titles contain no path separator",
          modelRes.flatMap(\.sessions).allSatisfy { !$0.title.contains("/") })
    check("multi-tool output is sorted by memory largest first",
          modelRes.map(\.tool.id) == ["llama-cpp", "mlx", "claude-code", "ollama"])
    check("model trees have no duplicate pids", noDuplicatePids(modelRes))

    // 8. Unrelated processes, orphans, and look-alike names do not match.
    let noiseTree: [ProcSample] = [
        proc(700, ppid: 1, name: "python3", path: "/usr/bin/python3",
             args: ["python3", "/Users/dev/scripts/report.py"], mem: 1 * gb),
        proc(701, ppid: 50, name: "claude-backup.sh", path: "/Users/dev/bin/claude-backup.sh",
             args: ["/Users/dev/bin/claude-backup.sh"], mem: 50 * mb),
        proc(702, ppid: 1, name: "Amphetamine", path: "/Applications/Amphetamine.app/Contents/MacOS/Amphetamine",
             mem: 80 * mb),
        proc(703, ppid: 1, name: "Gemini", path: "/Applications/Gemini.app/Contents/MacOS/Gemini",
             mem: 120 * mb),
        proc(704, ppid: 1, name: "zed", path: "/Applications/Zed.app/Contents/MacOS/zed",
             mem: 900 * mb),
        proc(705, ppid: 1, name: "Code Helper (Plugin)",
             path: "/Applications/Visual Studio Code.app/Contents/Frameworks/Code Helper (Plugin).app/Contents/MacOS/Code Helper (Plugin)",
             args: ["Code Helper (Plugin)", "--type=extensionHost"], mem: 600 * mb),
        proc(706, ppid: 1, name: "python3", path: "/Users/dev/app/venv/bin/python3",
             args: ["python3", "/Users/dev/app/main.py"], mem: 300 * mb),
        proc(707, ppid: 1, name: "node", path: "/opt/homebrew/bin/node",
             args: ["node", "/Users/dev/web/server.js", "--author", "claude"], mem: 200 * mb),
        proc(708, ppid: 1, name: "ClaudeStatusBar", path: "/Users/dev/tools/claude-status-widget/ClaudeStatusBar",
             mem: 40 * mb),
    ]
    let noiseRes = AIClassifier.group(noiseTree)
    check("unrelated python, look-alikes, Zed, generic VS Code, and orphans are all left out",
          noiseRes.isEmpty)
    check("noise tree has no duplicate pids", noDuplicatePids(noiseRes))

    // 9. Separable VS Code Copilot language server & ComfyUI python match properly.
    let specializedTree: [ProcSample] = [
        proc(800, ppid: 1, name: "Code Helper (Plugin)",
             path: "/Applications/Visual Studio Code.app/Contents/Frameworks/Code Helper (Plugin).app/Contents/MacOS/Code Helper (Plugin)",
             args: ["Code Helper (Plugin)", "--type=extensionHost"], mem: 500 * mb),
        proc(801, ppid: 800, name: "node",
             path: "/Applications/Visual Studio Code.app/Contents/Frameworks/Code Helper (Plugin).app/Contents/MacOS/Code Helper (Plugin)",
             args: ["node", "/Users/dev/.vscode/extensions/github.copilot-1.250.0/dist/language-server.js", "--stdio"],
             mem: 220 * mb),
        proc(802, ppid: 50, name: "python3", path: "/Users/dev/ComfyUI/venv/bin/python3",
             args: ["python3", "/Users/dev/ComfyUI/main.py", "--listen"], mem: 4 * gb),
        proc(803, ppid: 50, name: "ollama", path: "/opt/homebrew/bin/ollama",
             args: ["ollama", "serve"], dt: 1, mem: 40 * mb),
        proc(804, ppid: 803, name: "ollama_llama_server", path: "/Users/dev/.ollama/runners/ollama_llama_server",
             args: ["ollama_llama_server", "--model", "/Users/dev/.ollama/models/blobs/sha256-8934d96d3f08982e95922b2b7a2c626a1fe873d7c3b06e8e56d7bc0a1fef9246"],
             dt: 2, mem: 2 * gb),
        proc(805, ppid: 50, name: "codex", path: "/opt/homebrew/bin/codex",
             args: ["codex", "app", "/Users/dev/repos/mobile-app"], dt: 3, mem: 150 * mb),
    ]
    let specRes = AIClassifier.group(specializedTree)
    check("separable VS Code Copilot matches github-copilot while parent VS Code host is excluded",
          specRes.first { $0.tool.id == "github-copilot" }?.processCount == 1 &&
          !specRes.flatMap(\.sessions).flatMap(\.processes).contains { $0.pid == 800 })
    check("ComfyUI python matches comfyui",
          specRes.first { $0.tool.id == "comfyui" }?.processCount == 1)
    check("opaque sha256 blob model path falls back cleanly to Session 1",
          specRes.first { $0.tool.id == "ollama" }?.sessions.first?.title == "Session 1")
    check("positional project path argument sets session title",
          specRes.first { $0.tool.id == "codex" }?.sessions.first?.title == "mobile-app")
    check("specialized tree has no duplicate pids", noDuplicatePids(specRes))

    // 10. Cycle safety & determinism + probe output formatting.
    let cyclicTree: [ProcSample] = [
        proc(900, ppid: 901, name: "python3", mem: 10 * mb),
        proc(901, ppid: 900, name: "python3", mem: 10 * mb),
        proc(902, ppid: 902, name: "claude", path: "/usr/local/bin/claude", mem: 100 * mb),
    ]
    let cycRes1 = AIClassifier.group(cyclicTree)
    let cycRes2 = AIClassifier.group(cyclicTree)
    check("cyclic ppid graph terminates safely and is deterministic",
          cycRes1 == cycRes2 && cycRes1.count == 1 && cycRes1[0].processCount == 1)
    check("cyclic tree has no duplicate pids", noDuplicatePids(cycRes1))

    let probe = aiClassifierProbe(nestedTree)
    check("aiClassifierProbe formats tool lines and indented session lines",
          probe.contains("Claude Code") &&
          probe.contains("T3 Code") &&
          probe.contains("\n  billing (pid 404)"))

    // Privacy boundaries apply to model and folder titles alike.
    func title(_ name: String, _ arguments: [String]) -> String? {
        let path = name == "claude" ? "/opt/homebrew/Caskroom/claude-code/2.1.352/claude" : ""
        return AIClassifier.group([proc(910, name: name, path: path, args: [name] + arguments)])
            .first?.sessions.first?.title
    }
    check("path-shaped Claude and Codex prompts stay private",
          ["claude", "codex"].allSatisfy { name in
              ["/example", "/example one two", "~/project", "./demo"].allSatisfy { title(name, [$0]) == "Session 1" }
          })
    check("Ollama prompt tokens never override the model",
          ["/example one two", "--cwd=/example", "other.gguf"].allSatisfy {
              title("ollama", ["run", "llama3", $0]) == "llama3"
          })
    check("option separator ends all title scanning, including a missing value",
          title("claude", ["--", "--cwd=/example"]) == "Session 1" &&
          title("claude", ["--project", "--", "--workspace", "/example"]) == "Session 1" &&
          title("llama-server", ["--", "--model", "example"]) == "Session 1")
    check("model-like prompt files and option-like prompt values stay private",
          title("llama-cli", ["--prompt", "example.gguf"]) == "Session 1" &&
          title("llama-cli", ["--prompt", "--model=example"]) == "Session 1" &&
          title("claude", ["--system-prompt", "--cwd=/example"]) == "Session 1")
    check("only documented project positions allow whitespace-free paths",
          title("opencode", ["./client"]) == "client" &&
          title("opencode", ["~/work/client"]) == "client" &&
          title("opencode", ["run", "/example"]) == "Session 1" &&
          title("opencode", ["/some folder/client"]) == "Session 1" &&
          title("codex", ["app", "/client%20folder"]) == "Session 1")
    check("explicit folders accept short names with spaces and file URLs",
          title("claude", ["--workspace=file:///Users/dev/One%20Two%20Three"]) == "One Two Three" &&
          title("gemini-cli", ["--include-directories", "/work/site"]) == "site")
    let unsafe = ["--help", "/tmp/-option", " \t", "a\nb", "a\rb", "one two three four",
                  String(repeating: "x", count: 41), String(repeating: "Af", count: 16),
                  String(repeating: "b", count: 64)]
    check("both title cleaners reject flags, empty labels, prose, newlines, long labels and hex digests",
          unsafe.allSatisfy { value in
              title("claude", ["--cwd", value]) == "Session 1" &&
              title("llama-server", ["--model", value]) == "Session 1"
          } && title("claude", ["--cwd=/tmp/a%0Ab"]) == "Session 1")
    check("opaque Ollama model cannot fall through to a prompt or filename",
          title("ollama", ["run", String(repeating: "0", count: 64), "run", "example.gguf"]) == "Session 1")

    let native = proc(920, ppid: 400, name: "2.1.1", path: "/Users/dev/.local/share/claude/versions/2.1.1")
    let nativeTree = [native, proc(921, ppid: 920, name: "sh")]
    check("versioned native Claude owns its children standalone and under T3",
          [nativeTree, nativeTree + [nestedTree[0]]].allSatisfy { tree in
              AIClassifier.group(tree).first { $0.id == "claude-code" }?.sessions.first?.processes.map(\.pid) == [920, 921]
          })
    check("version-shaped names require the Claude versions directory and numeric components",
          AIClassifier.group([proc(922, name: "2.1.1", path: "/tmp/other/versions/2.1.1"),
                              proc(923, name: "2.x.1", path: "/tmp/claude/versions/2.x.1")]).isEmpty)

    func interpreted(_ name: String, _ arguments: [String]) -> String? {
        AIClassifier.matchRule(for: proc(930, name: name, args: [name] + arguments))?.tool.id
    }
    check("Python script arguments cannot impersonate modules or console scripts",
          interpreted("python", ["report.py", "-m", "aider"]) == nil &&
          interpreted("python", ["backup.py", "open-webui"]) == nil &&
          interpreted("python", ["-b", "backup.py", "open-webui"]) == nil &&
          interpreted("python3", ["-m", "unittest", "-m", "aider"]) == nil &&
          interpreted("python3", ["-X", "dev", "-m", "aider"]) == "aider")
    check("Node ignores package paths in ordinary arguments and preload values",
          interpreted("node", ["server.js", "opencode-ai"]) == nil &&
          interpreted("node", ["backup.js", "/src/@openai/codex/README.md"]) == nil &&
          interpreted("node", ["--require", "/src/@openai/codex/index.js", "server.js"]) == nil)
    check("Node wrapper ownership follows the actual entry script",
          interpreted("node", ["/src/@openai/codex/cli.js", "/src/@anthropic-ai/claude-code/cli.js"]) == "codex")
    check("uv and uvx match only their command slot",
          interpreted("uv", ["run", "--python", "3.12", "aider"]) == "aider" &&
          interpreted("uvx", ["--from", "open-webui", "open-webui", "serve"]) == "open-webui" &&
          interpreted("uv", ["tool", "run", "aider"]) == nil &&
          interpreted("uv", ["run", "report.py", "open-webui"]) == nil &&
          interpreted("uvx", ["--from", "aider", "report.py", "aider"]) == nil)

    let ambiguous: [(String, String, String)] = [
        ("goose", "session", "goose"), ("amp", "threads", "amp"), ("lms", "load", "lm-studio"),
        ("copilot", "--allow-all-tools", "github-copilot"), ("claude", "--permission-mode", "claude-code"),
        ("gemini", "--approval-mode", "gemini-cli"), ("kiro", "chat", "kiro"),
    ]
    check("all seven ambiguous names need evidence, including in foreign apps",
          ambiguous.allSatisfy { name, _, _ in
              AIClassifier.group([proc(940, name: name, path: "/tmp/bin/" + name),
                                  proc(941, name: name, path: "/Applications/Audio.app/Contents/MacOS/" + name)]).isEmpty
          } && interpreted("goose", ["postgres", "up"]) == nil)
    check("tool-specific commands corroborate all seven ambiguous names",
          ambiguous.allSatisfy { name, command, id in interpreted(name, [command, "test"]) == id })
    check("Homebrew Claude, Codex and known CLI installs match without arguments",
          AIClassifier.group([
              proc(942, name: "claude", path: "/opt/homebrew/Caskroom/claude-code/2.1.352/claude"),
              proc(943, name: "codex"), proc(944, name: "lms", path: "/Users/dev/.lmstudio/bin/lms"),
              proc(945, name: "amp", path: "/Users/dev/.amp/bin/amp"),
          ]).map(\.id) == ["amp", "claude-code", "codex", "lm-studio"])

    check("Homebrew distinguishes the Goose agent from database and text editor namesakes",
          AIClassifier.group([
              proc(946, name: "goose", path: "/opt/homebrew/Cellar/goose/3.30.2/bin/goose"),
              proc(947, name: "goose", path: "/opt/homebrew/Cellar/block-goose-cli/1.64.0/bin/goose"),
              proc(948, name: "amp", path: "/opt/homebrew/Cellar/amp/0.7/bin/amp"),
          ]).flatMap(\.sessions).map(\.rootPid) == [947])
    check("LM Studio model load uses the short model label",
          title("lms", ["load", "org/model.gguf"]) == "model")

    let duet = "/Applications/Claude Duet.app/Contents/"
    let duetResult = AIClassifier.group([
        proc(950, name: "Aibo", path: duet + "MacOS/Aibo"),
        proc(951, name: "AiboComputerUseHelper",
             path: duet + "XPCServices/AiboComputerUseHelper.xpc/Contents/MacOS/AiboComputerUseHelper"),
        proc(952, name: "Aibo", path: "/Applications/Claude Duet Preview.app/Contents/MacOS/Aibo"),
    ])
    check("Claude Duet and its detached XPC helper share one exact-bundle session",
          duetResult.count == 1 && duetResult[0].tool == AITool(id: "claude-duet", name: "Claude Duet", kind: .cloudAssistant) &&
          duetResult[0].sessions.count == 1 && duetResult[0].sessions[0].processes.map(\.pid) == [950, 951])

    let copyResult = AIClassifier.group([
        proc(960, ppid: 50, name: "chrome-native-host", path: "/Applications/Claude.app/Contents/Helpers/chrome-native-host"),
        electronTree[0], electronTree[7],
        proc(961, name: "Claude", path: "/Volumes/B/Claude.app/Contents/MacOS/Claude", dt: 2),
        proc(962, name: "Claude Helper", path: "/Volumes/B/Claude.app/Contents/Frameworks/Claude Helper.app/Contents/MacOS/Claude Helper"),
    ])
    let copies = copyResult.flatMap(\.sessions)
    check("detached crash reporter prefers the main app over an older browser bridge",
          copies.first { $0.rootPid == 300 }?.processes.map(\.pid) == [300, 960, 307])
    check("detached nested helper stays with the app copy on its own volume",
          copies.first { $0.rootPid == 961 }?.processes.map(\.pid) == [961, 962])
    check("two bundle paths produce exactly two sessions without duplicate pids",
          copies.count == 2 && noDuplicatePids(copyResult))
    let cursor = "/Applications/Cursor.app/Contents/"
    let embedded = AIClassifier.group([
        proc(970, name: "Cursor", path: cursor + "MacOS/Cursor"),
        proc(971, ppid: 970, name: "Claude Helper", path: cursor + "Frameworks/Claude Helper.app/Contents/MacOS/Claude Helper"),
        proc(972, ppid: 970, name: "codex", path: cursor + "Resources/bin/codex"),
        proc(973, ppid: 970, name: "copilot-language-server", path: cursor + "Resources/bin/copilot-language-server"),
    ])
    check("host editor owns embedded helpers while separate CLI and language server retain ownership",
          embedded.first { $0.id == "cursor" }?.sessions.first?.processes.map(\.pid) == [970, 971] &&
          embedded.first { $0.id == "codex" }?.processCount == 1 &&
          embedded.first { $0.id == "github-copilot" }?.processCount == 1 && noDuplicatePids(embedded))

    // Bundle ownership must survive missing parent links, missing mains and arbitrary input order.
    let detachedDuet = [
        proc(990, name: "AiboComputerUseHelper",
             path: duet + "XPCServices/AiboComputerUseHelper.xpc/Contents/MacOS/AiboComputerUseHelper", dt: 2, mem: 9 * mb),
        proc(991, name: "Service", path: duet + "Services/Service", dt: 1, mem: 8 * mb),
        proc(992, name: "Aibo", path: duet + "MacOS/Aibo", dt: 3, mem: 363 * mb),
    ]
    let detached = AIClassifier.group(detachedDuet)
    check("three launchd-parented Duet executables form one session rooted at Aibo",
          detached.flatMap(\.sessions).map(\.rootPid) == [992] &&
          detached.first?.sessions.first?.processes.map(\.pid) == [992, 991, 990] &&
          detached.first?.memoryBytes == 380 * mb && noDuplicatePids(detached))
    let withoutMain = Array(detachedDuet.prefix(2)) + [
        proc(993, ppid: 990, name: "sh"),
        proc(994, ppid: 50, name: "Service", path: duet + "MacOS/Service", dt: 1),
    ]
    let oldest = AIClassifier.group(withoutMain)
    let reversedOldest = AIClassifier.group(withoutMain.reversed())
    check("oldest bundle process wins without a main, breaking ties by pid and retaining descendants",
          oldest == reversedOldest && oldest.flatMap(\.sessions).map(\.rootPid) == [991] &&
          oldest.first?.processCount == 4 && noDuplicatePids(oldest) && noDuplicatePids(reversedOldest))
    let crossed = AIClassifier.group([
        proc(995, name: "Cursor", path: cursor + "MacOS/Cursor"),
        proc(996, ppid: 995, name: "Cursor", path: "/Volumes/B/Cursor.app/Contents/MacOS/Cursor"),
        proc(997, ppid: 996, name: "Service", path: cursor + "Helpers/Service"),
        proc(998, name: "codex", path: cursor + "Resources/bin/codex"),
        proc(999, ppid: 998, name: "sh"),
    ])
    check("bundle paths override crossed parent links while an independent embedded CLI owns its shell",
          crossed.first { $0.id == "cursor" }?.sessions.map { $0.processes.map(\.pid) } == [[995, 997], [996]] &&
          crossed.first { $0.id == "codex" }?.sessions.first?.processes.map(\.pid) == [998, 999] &&
          noDuplicatePids(crossed))

    // Working folders are real paths, with separate safety limits from argument text.
    func cwdTitle(_ cwd: String, args: [String] = []) -> String? {
        let usage = AIClassifier.group([proc(6000, name: "codex", args: ["codex"] + args, cwd: cwd)])
        guard noDuplicatePids(usage) else { return nil }
        return usage.first?.sessions.first?.title
    }
    let fallback = ["--cwd", "/work/fallback"]
    check("empty, root, home, system and bundle working directories fall through to folder options",
          ["", "/", "/Users/x", "/Users/x/", "/System/a", "/usr/bin", "/private/var/a", "/var/a",
           "/tmp/a", "/Library/a", "/work/Example.app", "/work/Editor.APP/Contents/Resources"]
            .allSatisfy { cwdTitle($0, args: fallback) == "fallback" })
    check("working folder exclusions match whole path components",
          cwdTitle("/tmp-project/client") == "client" && cwdTitle("/Users/x/demo.application/site") == "site")
    check("T3 worktree uses the project even below a checkout",
          cwdTitle("/Users/x/.t3/worktrees/storefront-api/t3-1a2b3c4d-0123456789abcdef") == "storefront-api" &&
          cwdTitle("/Users/x/.t3/worktrees/storefront-api/feature/subdir") == "storefront-api")
    check("project-local worktrees ignore both readable and opaque checkout names",
          [".claude/worktrees", ".git/worktrees", ".worktrees"].allSatisfy {
              cwdTitle("/Users/x/client/" + $0 + "/feature") == "client" &&
              cwdTitle("/Users/x/client/" + $0 + "/123/src") == "client"
          })
    check("opaque worktrees use the project before the hidden directory and never a home name",
          cwdTitle("/Users/x/client/.tool/worktrees/wt-abcdef12") == "client" &&
          cwdTitle("/Users/x/.tool/worktrees/123") == "Session 1")
    check("digest, UUID, short-prefixed hex and numeric folders yield the nearest meaningful ancestor",
          [String(repeating: "aF", count: 16), "123e4567-e89b-12d3-a456-426614174000",
           "t3-1a2b3c4d-0123456789abcdef", "wt-ABCDEF01", "123/456"].allSatisfy {
              cwdTitle("/Users/x/client/" + $0) == "client"
          } && cwdTitle("/Users/x/client/wt-abcdef1") == "wt-abcdef1")
    check("generic and hidden folders use a meaningful parent only",
          ["src", "app", "build", "dist", "bin", "tmp", "temp", "Desktop", "Documents", "Downloads", ".cache"]
            .allSatisfy { cwdTitle("/Users/x/Projects/my-app/" + $0) == "my-app" &&
                          cwdTitle("/Users/x/" + $0) == "Session 1" } &&
          cwdTitle("/Users/x/Documents/src") == "Session 1")
    let longFolder = String(repeating: "x", count: 30) + String(repeating: "y", count: 30)
    let shortened = cwdTitle("/Users/x/" + longFolder)
    check("long working folders keep both ends within 40 characters, without path separators",
          shortened == String(longFolder.prefix(20)) + "…" + String(longFolder.suffix(19)) &&
          shortened?.count == 40 && shortened?.contains("/") == false)
    check("four words are accepted only from working folders",
          cwdTitle("/Users/x/My Client Project 2026") == "My Client Project 2026" &&
          cwdTitle("/", args: ["--cwd", "/work/My Client Project 2026"]) == "Session 1")
    check("unsafe working folders fall through before truncation",
          ["-flag", "  -flag", "~", "  ", "line\nbreak", "line\rbreak", "one two three four five",
           "sha256-example", longFolder + "\nend"].allSatisfy { cwdTitle("/Users/x/" + $0, args: fallback) == "fallback" })
    let shared = AIClassifier.group([
        proc(6001, name: "codex", args: ["codex"] + fallback, cwd: "/Users/x/client", dt: 1.75),
        proc(6002, name: "codex", cwd: "/Users/x/client", dt: 1.75),
        proc(6003, ppid: 6001, name: "codex", cwd: "/Users/x/other"),
    ])
    check("root cwd beats child cwd and folder options while identical project titles keep distinct ids",
          shared.first?.sessions.map(\.title) == ["client", "client"] &&
          shared.first?.sessions.map(\.id) == ["6001-1700000001", "6002-1700000001"] && noDuplicatePids(shared))
    let childFolders = AIClassifier.group([
        proc(6004, name: "ollama", args: ["ollama", "--model", "example"] + fallback, cwd: "/"),
        proc(6005, ppid: 6004, name: "sh", cwd: "/Users/x/shell"),
        proc(6006, ppid: 6005, name: "ollama", cwd: "/Users/x/grandchild"),
        proc(6007, ppid: 6004, name: "ollama", cwd: "/Users/x"),
        proc(6008, ppid: 6004, name: "ollama", cwd: "/Users/x/runner", dt: 2),
        proc(6009, name: "ollama", args: ["ollama", "--model", "example"] + fallback, cwd: "/", dt: 3),
        proc(6010, name: "ollama", args: ["ollama", "--model", "example"], cwd: "/", dt: 4),
    ])
    check("only directly matched same-tool children supply cwd before root options and local model names",
          childFolders.first?.sessions.map(\.title) == ["runner", "fallback", "example"] && noDuplicatePids(childFolders))
    let editorTree = [
        proc(6011, name: "Cursor", path: cursor + "MacOS/Cursor", cwd: "/"),
        proc(6012, name: "Service", path: cursor + "Helpers/Service", cwd: "/Users/x/detached"),
        proc(6013, ppid: 6011, name: "cursor-agent", cwd: "/Users/x/client"),
    ]
    let editor = AIClassifier.group(editorTree)
    var changedTree = editorTree
    changedTree[0].cwd = "/Users/x/other"
    let changed = AIClassifier.group(changedTree)
    check("editor uses its direct agent's project and keeps its id when the root changes folders",
          editor.first?.sessions.first?.title == "client" && changed.first?.sessions.first?.title == "other" &&
          editor.first?.sessions.first?.id == changed.first?.sessions.first?.id &&
          noDuplicatePids(editor) && noDuplicatePids(changed))

    let cycle = [proc(980, ppid: 981, name: "sh"), proc(981, ppid: 982, name: "swift"),
                 proc(982, ppid: 980, name: "claude", path: "/opt/homebrew/bin/claude")]
    let expected = AIClassifier.group(cycle)
    let permutations = [[0,1,2], [0,2,1], [1,0,2], [1,2,0], [2,0,1], [2,1,0]]
    check("all six input orders preserve the full three-process cycle",
          expected.first?.sessions.first?.processes.map(\.pid) == [982, 980, 981] &&
          permutations.allSatisfy { AIClassifier.group($0.map { cycle[$0] }) == expected })
    let deep = (1000..<6000).reversed().map { i in
        proc(Int32(i), ppid: Int32(i - 1), name: i == 1000 ? "codex" : "sh")
    }
    let deepResult = AIClassifier.group(deep)
    check("leaf-first 5000-process chain resolves without recursion",
          deepResult.first?.sessions.first?.rootPid == 1000 && deepResult.first?.processCount == 5000 &&
          noDuplicatePids(deepResult))

    print(failures == 0 ? "ALL PASSED" : "\(failures) FAILED")
    return failures == 0
}

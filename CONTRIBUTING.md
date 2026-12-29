# Contributing to AI Watch

AI Watch is a small, zero-dependency Swift macOS app. Contributions are welcome, especially new tool rules in the AI catalog and hardware verification on additional Macs and macOS versions.

## Building and running the tests

Requirements:

- macOS 14 or newer
- Xcode Command Line Tools (`swiftc`, `lipo`, `codesign`, `hdiutil`)

Build the universal app bundle (`arm64` and `x86_64`) and run the automated test suite:

```bash
./build.sh
```

`build.sh` compiles `Sources/AIWatch/*.swift` for both architectures, combines them with `lipo`, ad-hoc signs `dist/AI Watch.app`, and runs `--selftest`.

To run the test suite or live sensor probes directly after building:

```bash
"dist/AI Watch.app/Contents/MacOS/AIWatch" --selftest
"dist/AI Watch.app/Contents/MacOS/AIWatch" --probe
"dist/AI Watch.app/Contents/MacOS/AIWatch" --ai-probe
"dist/AI Watch.app/Contents/MacOS/AIWatch" --sample 5
```

To build a shareable disk image (`dist/AIWatch-<version>.dmg`) and print its SHA-256 checksum:

```bash
./package.sh
```

## Adding an AI tool to the catalog

Tool recognition lives in `Sources/AIWatch/AIClassifier.swift`.

1. **Confirm the tool is separable.**
   Only add tools whose processes can be distinguished from ordinary work. Monolithic editors that run AI inside their main binary (such as Zed) and generic VS Code extension hosts are intentionally excluded. Tools running inside a Docker Linux VM are not directly visible to macOS process sampling.

2. **Add an `AIToolRule` entry to `AIClassifier.catalog`.**
   - Pick a stable lowercase `id` (for example, `"claude-code"`), a display `name`, and a `kind` (`.codingAgent`, `.cloudAssistant`, `.editor`, or `.localModel`).
   - Watch the catalog order: coding-agent CLIs and language servers go before desktop wrapper apps and editors so a CLI launched inside an editor or orchestrator starts its own session.
   - Use exact matches, never loose substrings:
     - `exactNames`: case-sensitive executable names (matched against `sample.name` and the basename of `sample.path`).
     - `electronAppNames`: case-sensitive desktop app display names (automatically matches `<App>`, `<App> Helper`, and `<App> Helper (<Variant>)`).
     - `appBundles` or `appBundlePrefixes`: `.app` bundle directory names matched as whole path components.
     - `pathComponentSequences`: consecutive lowercase path components in `sample.path`.
     - `scriptMatches`: `AIToolRule.ScriptMatch` entries for tools hosted by `node`, `python`, `uv`, `uvicorn`, `gunicorn`, `code helper`, `code helper (plugin)`, or `electron`. Specify `interpreters` plus `scriptBasenames`, `argPathComponentSequences`, `scriptPathComponentPrefixes`, or `argTokenSequences`.
     - `note`: state how you verified the process or bundle names and your confidence level.

3. **Corroborate ambiguous short executable names.**
   If an entry in `exactNames` or `scriptBasenames` is a short or common word that could collide with an unrelated program (like `goose`, `amp`, `lms`, `copilot`, `claude`, `gemini`, or `kiro`), add an entry to `AIClassifier.evidence` with tool-specific Homebrew packages, install path sequences, subcommands, or CLI options. A bare binary of the same name in another directory will then be ignored.

4. **Check session naming and privacy.**
   Session titles come from the process working folder (`cwd`), recognized directory flags (`directoryFlags`), documented project path positions, or, for `.localModel` tools only, recognized model flags or subcommands (`titleCandidate`). Never extract a session title from free-text prompt arguments. Any title must pass `safeLabel` in `AIClassifier.swift` and `AIMonitor.safeTitle` in `AIMonitor.swift`.

5. **Add self-test checks in `aiClassifierSelfTest()`.**
   At the bottom of `Sources/AIWatch/AIClassifier.swift`, add synthetic `ProcSample` test cases that check:
   - Your tool matches its real binary, bundle, or interpreter command line and groups its child processes into one session.
   - `noDuplicatePids` stays true.
   - Nesting works as expected if your tool runs inside another AI app or launches another AI CLI.
   - Look-alike process names and unrelated scripts do not match.

6. **Verify locally.**
   Run `./build.sh` so `--selftest` passes, then start the real tool on your Mac and check the output of:

   ```bash
   "dist/AI Watch.app/Contents/MacOS/AIWatch" --ai-probe
   ```

## Rules for sensor and sampling code

- **No admin rights.** Every sensor and process query must run as a regular user without `sudo`, helper daemons, or elevated permissions.
- **Degrade to "not available", never guess.** If a Mac, architecture (`arm64` vs. `x86_64`), or macOS version does not expose a counter, return `nil` or `available = false` and show `n/a` (or hide the reading). Never invent estimates that cannot be verified against hardware readings.
- **Stay off the main thread and avoid stalls.** Samplers must not sleep or spawn subprocesses inside `sample()`.
- **Keep everything local and private.** Do not add network calls. Never store, log, or display raw command-line arguments, prompt text, or environment variables.
- **Add tests for new decoders and logic.** Follow the pattern in `SelfTest.swift` and the `*SelfTest()` functions in each sampler file so `./build.sh` catches regressions on both Apple silicon and Intel.

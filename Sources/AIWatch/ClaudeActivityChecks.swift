import Foundation
import SQLite3

// Checks for the Claude Code activity counter (ClaudeActivity.swift): the transcript scan,
// the totals and the price table. They work on throwaway files, never the real records.

private var caFailures = 0
private var caCount = 0

private func caCheck(_ condition: Bool, _ message: String, line: UInt = #line) {
    caCount += 1
    if !condition { caFailures += 1; print("FAIL  claude activity [line \(line)] \(message)") }
}

private func caCheckEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String, line: UInt = #line) {
    caCheck(actual == expected, "\(message): got \(actual), expected \(expected)", line: line)
}

func claudeActivitySelfTest() -> Bool {
    caFailures = 0; caCount = 0
    runStatsChecks()
    runScannerChecks()
    if caFailures == 0 { print("PASS  claude activity: \(caCount) checks") }
    return caFailures == 0
}


// Fixture DB exercises TokenStatsDB window bucketing against a fixed `now`
// (2026-06-15T20:00:00Z) and a fixed America/Los_Angeles calendar so the
// local-day boundary is deterministic: local day start = 07:00:00Z (PDT).
//
// Rows (all sums and costs hand-computed below):
//   1. today    19:00:00Z  claude-haiku-4-5-20251001   1000/2000/500/100
//   2. today    18:00:00Z  claude-opus-4-6-20260115      10/  20/ 30/ 40
//   3. today    19:30:00Z  claude-sonnet-4-6-20251201   100/ 200/300/400
//   4. boundary 06:30:00Z  claude-haiku-4-5-20251001      7/   8/  9/ 10
//      (30 min BEFORE the local day start; same UTC date prefix as "today",
//       so the old Python local-date-vs-UTC-prefix comparison would have
//       wrongly counted it in today. Must count in week only.)
//   5. 3d old   06-12       claude-opus-4-5 (exact key)   50/  60/ 70/ 80
//   6. 20d old  05-26       NULL model (COALESCE path)    11/  12/ 13/ 14
//   7. 45d old  05-01       claude-haiku-4-5-20251001  outside every window

private func checkClose(_ actual: Double, _ expected: Double, _ message: String,
                        tolerance: Double = 1e-9,
                        line: UInt = #line) {
    caCheck(abs(actual - expected) < tolerance,
          "\(message): got \(actual), expected \(expected)", line: line)
}

func runStatsChecks() {
    // --- TokenPricing resolution ---
    let opus = TokenPricing.Rates(5.00, 25.00, 6.25, 0.50)
    let sonnet = TokenPricing.Rates(3.00, 15.00, 3.75, 0.30)
    let haiku = TokenPricing.Rates(1.00, 5.00, 1.25, 0.10)

    caCheckEqual(TokenPricing.rates(for: "claude-opus-4-5"), opus, "exact key match")
    caCheckEqual(TokenPricing.rates(for: "claude-sonnet-4-6"), sonnet, "exact key match sonnet")
    caCheckEqual(TokenPricing.rates(for: "claude-haiku-4-5-20251001"), haiku, "dated id prefix match")
    caCheckEqual(TokenPricing.rates(for: "claude-opus-9-experimental"), opus,
               "substring family fallback -> opus rates")
    caCheckEqual(TokenPricing.rates(for: "claude-fable-5"), TokenPricing.Rates(10.00, 50.00, 12.50, 1.00),
               "fable exact key match")
    caCheckEqual(TokenPricing.rates(for: "claude-mythos-7-preview"), TokenPricing.Rates(10.00, 50.00, 12.50, 1.00),
               "mythos substring family fallback -> fable rates")
    caCheckEqual(TokenPricing.rates(for: "SONNET-future"), sonnet, "case-insensitive family fallback")
    caCheck(TokenPricing.rates(for: "gpt-5") == nil, "unknown model -> nil")
    caCheck(TokenPricing.rates(for: nil) == nil, "nil model -> nil")
    caCheck(TokenPricing.rates(for: "") == nil, "empty model -> nil (Python `if not model`)")
    caCheckEqual(TokenPricing.cost(model: "gpt-5", input: 1000, output: 1000,
                                 cacheRead: 1000, cacheCreation: 1000), 0,
               "unknown model cost is 0")
    checkClose(TokenPricing.cost(model: "claude-haiku-4-5-20251001", input: 1000,
                                 output: 2000, cacheRead: 500, cacheCreation: 100),
               0.011175, "hand-computed haiku cost")

    // --- ISO8601.parse handles the stored millisecond format ---
    let frac = ISO8601.parse("2026-03-03T06:02:57.935Z")
    caCheck(frac != nil, "ISO8601.parse accepts .SSS'Z' timestamps")
    if let frac {
        checkClose(frac.timeIntervalSince1970.truncatingRemainder(dividingBy: 1), 0.935,
                   "fractional seconds preserved", tolerance: 0.001)
    }

    // --- Fixture DB ---
    let dir = FileManager.default.temporaryDirectory
    let dbPath = dir.appendingPathComponent("usage-core-stats-checks.db").path
    try? FileManager.default.removeItem(atPath: dbPath)

    var db: OpaquePointer?
    guard sqlite3_open_v2(dbPath, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK else {
        caCheck(false, "fixture DB creation failed at \(dbPath)")
        sqlite3_close(db)
        return
    }
    let setup = """
        CREATE TABLE turns (
            id INTEGER PRIMARY KEY,
            session_id TEXT,
            timestamp TEXT,
            model TEXT,
            input_tokens INT,
            output_tokens INT,
            cache_read_tokens INT,
            cache_creation_tokens INT,
            tool_name TEXT,
            cwd TEXT
        );
        INSERT INTO turns (session_id, timestamp, model, input_tokens, output_tokens,
                           cache_read_tokens, cache_creation_tokens, tool_name, cwd) VALUES
        ('s1','2026-06-15T19:00:00.000Z','claude-haiku-4-5-20251001',1000,2000,500,100,'Bash','/tmp'),
        ('s2','2026-06-15T18:00:00.000Z','claude-opus-4-6-20260115',10,20,30,40,NULL,'/tmp'),
        ('s3','2026-06-15T19:30:00.000Z','claude-sonnet-4-6-20251201',100,200,300,400,'Read','/tmp'),
        ('s4','2026-06-15T06:30:00.000Z','claude-haiku-4-5-20251001',7,8,9,10,NULL,'/tmp'),
        ('s5','2026-06-12T20:00:00.000Z','claude-opus-4-5',50,60,70,80,NULL,'/tmp'),
        ('s6','2026-05-26T20:00:00.000Z',NULL,11,12,13,14,NULL,NULL),
        ('s7','2026-05-01T20:00:00.000Z','claude-haiku-4-5-20251001',999999,999999,999999,999999,NULL,'/tmp');
        """
    caCheckEqual(sqlite3_exec(db, setup, nil, nil, nil), SQLITE_OK, "fixture schema + inserts")
    sqlite3_close(db)

    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(identifier: "America/Los_Angeles")!
    let now = ISO8601.parse("2026-06-15T20:00:00.000Z")!

    let stats = TokenStatsDB(path: dbPath).stats(now: now, calendar: cal)
    caCheck(stats != nil, "fixture stats non-nil")
    if let s = stats {
        // today: rows 1-3 only. Row 4 shares today's UTC date prefix but is
        // before the local day start; counting it would be the Python bug.
        caCheckEqual(s.today.turns, 3, "today turns (boundary row excluded)")
        caCheckEqual(s.today.input, 1110, "today input")
        caCheckEqual(s.today.output, 2220, "today output")
        caCheckEqual(s.today.cacheRead, 830, "today cacheRead")
        caCheckEqual(s.today.cacheCreation, 540, "today cacheCreation")
        checkClose(s.today.cost, 0.01688, "today cost")

        // week: rows 1-5 (boundary row counts here).
        caCheckEqual(s.week.turns, 5, "week turns (boundary row included)")
        caCheckEqual(s.week.input, 1167, "week input")
        caCheckEqual(s.week.output, 2288, "week output")
        caCheckEqual(s.week.cacheRead, 909, "week cacheRead")
        caCheckEqual(s.week.cacheCreation, 630, "week cacheCreation")
        checkClose(s.week.cost, 0.0192254, "week cost")

        // month: rows 1-6; NULL model adds tokens at cost 0; 45d row excluded.
        caCheckEqual(s.month.turns, 6, "month turns")
        caCheckEqual(s.month.input, 1178, "month input")
        caCheckEqual(s.month.output, 2300, "month output")
        caCheckEqual(s.month.cacheRead, 922, "month cacheRead")
        caCheckEqual(s.month.cacheCreation, 644, "month cacheCreation")
        checkClose(s.month.cost, 0.0192254, "month cost (NULL model adds 0)")

        caCheckEqual(s.newestTurn, ISO8601.parse("2026-06-15T19:30:00.000Z"), "newest turn")
    }

    // --- Repeats of one reply count once (dedup_key), across files too ---
    let dedupPath = dir.appendingPathComponent("usage-core-dedup-checks.db").path
    try? FileManager.default.removeItem(atPath: dedupPath)
    var ddb: OpaquePointer?
    if sqlite3_open_v2(dedupPath, &ddb, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK {
        let rows = """
            CREATE TABLE turns (id INTEGER PRIMARY KEY, session_id TEXT, timestamp TEXT, model TEXT,
                input_tokens INT, output_tokens INT, cache_read_tokens INT, cache_creation_tokens INT,
                tool_name TEXT, cwd TEXT, source_path TEXT, dedup_key TEXT);
            INSERT INTO turns (session_id, timestamp, model, input_tokens, output_tokens,
                cache_read_tokens, cache_creation_tokens, source_path, dedup_key) VALUES
            ('s1','2026-06-15T19:00:00.000Z','claude-haiku-4-5',100,10,0,0,'a.jsonl','m1|r1'),
            ('s1','2026-06-15T19:00:00.000Z','claude-haiku-4-5',100,10,0,0,'b.jsonl','m1|r1'),
            ('s1','2026-06-15T19:01:00.000Z','claude-haiku-4-5',5,1,0,0,'a.jsonl',NULL),
            ('s1','2026-06-15T19:01:00.000Z','claude-haiku-4-5',5,1,0,0,'a.jsonl',NULL);
            """
        caCheckEqual(sqlite3_exec(ddb, rows, nil, nil, nil), SQLITE_OK, "dedup fixture")
        sqlite3_close(ddb)
        let d = TokenStatsDB(path: dedupPath).stats(now: now, calendar: cal)
        caCheckEqual(d?.today.turns, 3, "same key counted once; rows without a key all count")
        caCheckEqual(d?.today.input, 110, "deduped input")
    } else {
        caCheck(false, "dedup fixture DB failed")
    }
    try? FileManager.default.removeItem(atPath: dedupPath)

    // --- missing DB -> nil ---
    let missing = dir.appendingPathComponent("missing-\(UUID().uuidString).db").path
    caCheck(TokenStatsDB(path: missing).stats() == nil, "missing DB -> nil")

    try? FileManager.default.removeItem(atPath: dbPath)
}


// Builds a throwaway projects dir + JSONL fixture, scans it into a temp DB,
// and asserts the parity rules from scanner.py: only assistant records with
// non-zero usage become turns; user/system/malformed lines are ignored;
// tool_name comes from the first tool_use content item.

func runScannerChecks() {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("cub-scan-\(ProcessInfo.processInfo.processIdentifier)")
    let projects = root.appendingPathComponent("projects/-proj")
    let dbPath = root.appendingPathComponent("usage.db").path
    try? fm.removeItem(at: root)
    try? fm.createDirectory(at: projects, withIntermediateDirectories: true)

    // 8 lines: 3 real turns, everything else ignored/skipped.
    let lines = [
        // assistant, real usage -> turn 1
        #"{"type":"assistant","sessionId":"s1","timestamp":"2026-07-01T10:00:00.000Z","cwd":"/Users/x/Proj","gitBranch":"main","message":{"model":"claude-opus-4-8","usage":{"input_tokens":5,"output_tokens":100,"cache_read_input_tokens":2000,"cache_creation_input_tokens":300},"content":[{"type":"text"}]}}"#,
        // user -> ignored (but updates session meta)
        #"{"type":"user","sessionId":"s1","timestamp":"2026-07-01T10:00:05.000Z","cwd":"/Users/x/Proj"}"#,
        // assistant, all-zero usage -> skipped
        #"{"type":"assistant","sessionId":"s1","timestamp":"2026-07-01T10:00:10.000Z","message":{"model":"claude-opus-4-8","usage":{"input_tokens":0,"output_tokens":0,"cache_read_input_tokens":0,"cache_creation_input_tokens":0}}}"#,
        // assistant with tool_use content -> turn 2, tool_name=Bash
        #"{"type":"assistant","sessionId":"s1","timestamp":"2026-07-01T10:00:20.000Z","cwd":"/Users/x/Proj","message":{"model":"claude-haiku-4-5","usage":{"input_tokens":3,"output_tokens":50,"cache_read_input_tokens":0,"cache_creation_input_tokens":0},"content":[{"type":"thinking"},{"type":"tool_use","name":"Bash"}]}}"#,
        // second session, real usage -> turn 3
        #"{"type":"assistant","sessionId":"s2","timestamp":"2026-07-02T09:00:00.000Z","cwd":"/Users/x/Other","message":{"model":"claude-sonnet-5","usage":{"input_tokens":10,"output_tokens":20,"cache_read_input_tokens":0,"cache_creation_input_tokens":0}}}"#,
        // malformed JSON -> skipped
        #"{"type":"assistant" BROKEN"#,
        // no sessionId -> skipped
        #"{"type":"assistant","timestamp":"2026-07-02T09:01:00.000Z","message":{"usage":{"output_tokens":5}}}"#,
        // unrelated type -> ignored
        #"{"type":"summary","summary":"x"}"#,
    ]
    let file = projects.appendingPathComponent("e5f0f56a.jsonl")
    try? (lines.joined(separator: "\n") + "\n").write(to: file, atomically: true, encoding: .utf8)

    do {
        let s = try TranscriptScanner(projectsDir: root.appendingPathComponent("projects").path,
                                      dbPath: dbPath).scan()
        caCheckEqual(s.files, 1, "scanner sees one jsonl file")
        caCheckEqual(s.turns, 3, "only non-zero-usage assistant records become turns")
        caCheckEqual(s.sessions, 2, "two distinct sessions")
    } catch {
        caCheck(false, "scanner threw: \(error)")
    }

    // Read the produced DB through TokenStatsDB using a `now` inside the fixture
    // window so the month bucket includes every fixture turn.
    let now = ISO8601.parse("2026-07-02T20:00:00.000Z")!
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(identifier: "America/Los_Angeles")!
    if let stats = TokenStatsDB(path: dbPath).stats(now: now, calendar: cal) {
        caCheckEqual(stats.month.turns, 3, "month rollup counts all 3 turns")
        // input 5+3+10=18, output 100+50+20=170, cacheRead 2000, cacheCreation 300
        caCheckEqual(stats.month.input, 18, "month input sum")
        caCheckEqual(stats.month.output, 170, "month output sum")
        caCheckEqual(stats.month.cacheRead, 2000, "month cache-read sum")
        caCheckEqual(stats.month.cacheCreation, 300, "month cache-creation sum")
        caCheckEqual(stats.newestTurn, ISO8601.parse("2026-07-02T09:00:00.000Z"), "newest turn")
    } else {
        caCheck(false, "TokenStatsDB could not read scanned DB")
    }

    let scanner = TranscriptScanner(projectsDir: root.appendingPathComponent("projects").path,
                                    dbPath: dbPath)

    // Incremental: an unchanged file is not re-parsed and nothing is duplicated.
    if let again = try? scanner.scan() {
        caCheckEqual(again.turns, 3, "re-scan is idempotent (no duplicates)")
        caCheckEqual(again.changedFiles, 0, "unchanged file is skipped")
        caCheckEqual(again.sessions, 2, "sessions kept on a no-op scan")
    } else { caCheck(false, "second scan threw") }

    // A changed file is re-parsed: append one more s2 turn.
    let extra = #"{"type":"assistant","sessionId":"s2","timestamp":"2026-07-02T09:05:00.000Z","cwd":"/Users/x/Other","message":{"model":"claude-sonnet-5","usage":{"input_tokens":1,"output_tokens":1}}}"#
    if let h = try? FileHandle(forWritingTo: file) {
        h.seekToEndOfFile(); h.write(Data((extra + "\n").utf8)); try? h.close()
    }
    if let s = try? scanner.scan() {
        caCheckEqual(s.changedFiles, 1, "appended file is re-parsed")
        caCheckEqual(s.turns, 4, "appended turn counted once, old turns not duplicated")
        caCheckEqual(s.sessions, 2, "still two sessions")
    } else { caCheck(false, "scan after append threw") }

    // Same session split across two files: the sessions row sums both files.
    let file2 = projects.appendingPathComponent("f00.jsonl")
    let more = #"{"type":"assistant","sessionId":"s1","timestamp":"2026-07-03T10:00:00.000Z","cwd":"/Users/x/Proj","message":{"model":"claude-opus-4-8","usage":{"input_tokens":7,"output_tokens":0}}}"#
    try? (more + "\n").write(to: file2, atomically: true, encoding: .utf8)
    if let s = try? scanner.scan() {
        caCheckEqual(s.changedFiles, 1, "only the new file is parsed")
        caCheckEqual(s.turns, 5, "turns from both files")
        caCheckEqual(sessionTurns(dbPath, "s1"), 3, "s1 turn_count sums across files")
        caCheckEqual(sessionLast(dbPath, "s1"), "2026-07-03T10:00:00.000Z", "s1 last timestamp across files")
    } else { caCheck(false, "scan with second file threw") }

    // A deleted file's rows disappear.
    try? fm.removeItem(at: file2)
    if let s = try? scanner.scan() {
        caCheckEqual(s.removedFiles, 1, "deleted file noticed")
        caCheckEqual(s.turns, 4, "deleted file's turns removed")
        caCheckEqual(sessionTurns(dbPath, "s1"), 2, "s1 back to its first-file count")
    } else { caCheck(false, "scan after delete threw") }

    // Old-format DB (no source_path column) is upgraded and rebuilt, not duplicated.
    let oldDB = root.appendingPathComponent("old.db").path
    var h: OpaquePointer?
    sqlite3_open(oldDB, &h)
    sqlite3_exec(h, """
        CREATE TABLE turns (id INTEGER PRIMARY KEY AUTOINCREMENT, session_id TEXT, timestamp TEXT,
          model TEXT, input_tokens INTEGER, output_tokens INTEGER, cache_read_tokens INTEGER,
          cache_creation_tokens INTEGER, tool_name TEXT, cwd TEXT);
        CREATE TABLE processed_files (path TEXT PRIMARY KEY, mtime REAL, lines INTEGER);
        INSERT INTO turns (session_id, timestamp, input_tokens) VALUES ('stale','2026-01-01T00:00:00.000Z',9);
        """, nil, nil, nil)
    sqlite3_close(h)
    if let s = try? TranscriptScanner(projectsDir: root.appendingPathComponent("projects").path,
                                      dbPath: oldDB).scan() {
        caCheckEqual(s.turns, 4, "old-format DB rebuilt from transcripts (stale row gone)")
    } else { caCheck(false, "scan of old-format DB threw") }

    // Streaming reader: lines split across 1 MB chunk boundaries come out whole.
    let big = root.appendingPathComponent("big.txt")
    let longLine = String(repeating: "x", count: 1_500_000)
    try? ["a", longLine, "", "b", "tail-no-newline"].joined(separator: "\n")
        .write(to: big, atomically: true, encoding: .utf8)
    var seen: [Int] = []
    TranscriptScanner.forEachLine(big.path) { seen.append($0.count); return true }
    caCheckEqual(seen, [1, 1_500_000, 1, 15], "line reader handles long lines, blank lines, no final newline")

    // projectName helper mirrors scanner.py's last-two-components rule.
    caCheckEqual(TranscriptScanner.projectName(fromCwd: "/Users/x/Proj"), "x/Proj", "project name last 2")
    caCheckEqual(TranscriptScanner.projectName(fromCwd: ""), "unknown", "empty cwd -> unknown")

    try? fm.removeItem(at: root)
}

private func sessionTurns(_ dbPath: String, _ sid: String) -> Int {
    Int(sessionColumn(dbPath, "turn_count", sid) ?? "-1") ?? -1
}

private func sessionLast(_ dbPath: String, _ sid: String) -> String {
    sessionColumn(dbPath, "last_timestamp", sid) ?? ""
}

private func sessionColumn(_ dbPath: String, _ col: String, _ sid: String) -> String? {
    var db: OpaquePointer?
    guard sqlite3_open_v2(dbPath, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return nil }
    defer { sqlite3_close(db) }
    var st: OpaquePointer?
    guard sqlite3_prepare_v2(db, "SELECT \(col) FROM sessions WHERE session_id = '\(sid)'", -1, &st, nil) == SQLITE_OK
    else { return nil }
    defer { sqlite3_finalize(st) }
    guard sqlite3_step(st) == SQLITE_ROW, let c = sqlite3_column_text(st, 0) else { return nil }
    return String(cString: c)
}

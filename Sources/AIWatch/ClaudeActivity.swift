import Foundation
import SQLite3

// Claude Code activity: how many replies and tokens Claude Code produced on this Mac, counted
// from the records Claude Code itself keeps under ~/.claude/projects. Nothing here uses the
// network or any sign-in. The counts are kept in a small database of AI Watch's own.

enum ClaudeActivityPaths {
    /// Claude Code's own records. Read only.
    static var projects: String { NSHomeDirectory() + "/.claude/projects" }
    /// AI Watch's count of them.
    static var database: String { HistoryLocation.directory.appendingPathComponent("claude-activity.db").path }
}

// MARK: - Token stats (from the activity database, read-only)

struct TokenWindowStats: Sendable, Codable, Equatable {
    var turns: Int
    var input: Int
    var output: Int
    var cacheRead: Int
    var cacheCreation: Int
    var cost: Double

    init(turns: Int, input: Int, output: Int, cacheRead: Int, cacheCreation: Int, cost: Double) {
        self.turns = turns
        self.input = input
        self.output = output
        self.cacheRead = cacheRead
        self.cacheCreation = cacheCreation
        self.cost = cost
    }
}

struct TokenStats: Sendable, Codable, Equatable {
    var today: TokenWindowStats
    var week: TokenWindowStats
    var month: TokenWindowStats
    /// Newest turns.timestamp in the DB; drives the "scanner stale" banner.
    var newestTurn: Date?

    init(today: TokenWindowStats, week: TokenWindowStats, month: TokenWindowStats, newestTurn: Date?) {
        self.today = today
        self.week = week
        self.month = month
        self.newestTurn = newestTurn
    }
}

// MARK: - Shared formatting helpers

func formatTokenCount(_ n: Int) -> String {
    if n >= 1_000_000_000 { return String(format: "%.2fB", Double(n) / 1_000_000_000) }
    if n >= 1_000_000 { return String(format: "%.2fM", Double(n) / 1_000_000) }
    if n >= 1_000 { return String(format: "%.1fK", Double(n) / 1_000) }
    return String(n)
}

/// ISO8601 parsing tolerant of optional fractional seconds. Formatters are
/// created per call: ISO8601DateFormatter is not Sendable, and we parse a
/// handful of dates per poll at most.
enum ISO8601 {
    static func parse(_ s: String) -> Date? {
        let frac = ISO8601DateFormatter()
        frac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = frac.date(from: s) { return d }
        return ISO8601DateFormatter().date(from: s)
    }
}


// Read-only SQLite over the activity database (system libsqlite3, no dependencies).
// Reopens per refresh, SQLITE_OPEN_READONLY | URI, busy_timeout 2000ms.
// Window bounds computed in Swift as UTC strings formatted exactly like the
// stored data (yyyy-MM-dd'T'HH:mm:ss.SSS'Z') so string comparison in SQL is
// chronological. The today window converts the LOCAL day boundaries to UTC
// strings, which fixes the Python bug of comparing the local date to the UTC
// timestamp prefix.

// SQLite's SQLITE_TRANSIENT macro does not import into Swift; this is the
// documented equivalent (forces SQLite to copy bound strings immediately).
private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

struct TokenStatsDB: Sendable {
    let path: String

    init(path: String = ClaudeActivityPaths.database) {
        self.path = path
    }

    /// nil when the DB is missing/unreadable. On BUSY after the timeout the
    /// caller keeps its previous stats.
    func stats(now: Date = Date(), calendar: Calendar = .current) -> TokenStats? {
        // A scan is writing the DB: skip this refresh (caller keeps old stats).
        guard UsageDBGate.lock.try() else { return nil }
        defer { UsageDBGate.lock.unlock() }

        var db: OpaquePointer?
        let openRC = sqlite3_open_v2("file:\(path)?mode=ro", &db,
                                     SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil)
        guard openRC == SQLITE_OK, let db else {
            // sqlite3_open_v2 can hand back a handle even on failure.
            sqlite3_close(db)
            return nil
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 2000)

        // DateFormatter is not Sendable; created per call (one call per 600s).
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSS'Z'"
        fmt.timeZone = TimeZone(identifier: "UTC")
        fmt.locale = Locale(identifier: "en_US_POSIX")

        let dayStart = calendar.startOfDay(for: now)
        let nextDayStart = calendar.date(byAdding: .day, value: 1, to: dayStart)
            ?? dayStart.addingTimeInterval(86_400)
        let farFuture = "9999-12-31T00:00:00.000Z"

        let sql = """
            SELECT COALESCE(model,'unknown'), SUM(i), SUM(o), SUM(cr), SUM(cc), COUNT(*) FROM ( \
              SELECT MAX(model) AS model, MAX(input_tokens) AS i, MAX(output_tokens) AS o, \
                     MAX(cache_read_tokens) AS cr, MAX(cache_creation_tokens) AS cc \
              FROM turns WHERE timestamp >= ?1 AND timestamp < ?2 \
              GROUP BY COALESCE(dedup_key, 'row:' || id) \
            ) GROUP BY model
            """
        // A DB from before dedup_key (until the next scan migrates it).
        let legacySQL = """
            SELECT COALESCE(model,'unknown'), SUM(input_tokens), SUM(output_tokens), \
            SUM(cache_read_tokens), SUM(cache_creation_tokens), COUNT(*) \
            FROM turns WHERE timestamp >= ?1 AND timestamp < ?2 GROUP BY model
            """
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) != SQLITE_OK {
            sqlite3_finalize(stmt); stmt = nil
            guard sqlite3_prepare_v2(db, legacySQL, -1, &stmt, nil) == SQLITE_OK else { return nil }
        }
        guard let stmt else { return nil }
        defer { sqlite3_finalize(stmt) }

        guard let today = runWindow(stmt, from: fmt.string(from: dayStart),
                                    to: fmt.string(from: nextDayStart)),
              let week = runWindow(stmt, from: fmt.string(from: now.addingTimeInterval(-7 * 86_400)),
                                   to: farFuture),
              let month = runWindow(stmt, from: fmt.string(from: now.addingTimeInterval(-30 * 86_400)),
                                    to: farFuture)
        else { return nil }

        var maxStmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT MAX(timestamp) FROM turns", -1, &maxStmt, nil) == SQLITE_OK,
              let maxStmt else { return nil }
        defer { sqlite3_finalize(maxStmt) }
        var newestTurn: Date?
        switch sqlite3_step(maxStmt) {
        case SQLITE_ROW:
            if let text = sqlite3_column_text(maxStmt, 0) {
                newestTurn = ISO8601.parse(String(cString: UnsafeRawPointer(text)
                    .assumingMemoryBound(to: CChar.self)))
            }
        case SQLITE_DONE:
            break
        default:
            return nil
        }

        return TokenStats(today: today, week: week, month: month, newestTurn: newestTurn)
    }

    /// One prepared statement, rebound per window. nil on any step failure
    /// (SQLITE_BUSY/LOCKED after the timeout, corruption) so the caller can
    /// keep serving its previous stats.
    private func runWindow(_ stmt: OpaquePointer, from: String, to: String) -> TokenWindowStats? {
        sqlite3_reset(stmt)
        sqlite3_clear_bindings(stmt)
        guard sqlite3_bind_text(stmt, 1, from, -1, SQLITE_TRANSIENT) == SQLITE_OK,
              sqlite3_bind_text(stmt, 2, to, -1, SQLITE_TRANSIENT) == SQLITE_OK else {
            return nil
        }
        var total = TokenWindowStats(turns: 0, input: 0, output: 0,
                                     cacheRead: 0, cacheCreation: 0, cost: 0)
        while true {
            switch sqlite3_step(stmt) {
            case SQLITE_ROW:
                let model = sqlite3_column_text(stmt, 0).map {
                    String(cString: UnsafeRawPointer($0).assumingMemoryBound(to: CChar.self))
                }
                let input = Int(sqlite3_column_int64(stmt, 1))
                let output = Int(sqlite3_column_int64(stmt, 2))
                let cacheRead = Int(sqlite3_column_int64(stmt, 3))
                let cacheCreation = Int(sqlite3_column_int64(stmt, 4))
                total.turns += Int(sqlite3_column_int64(stmt, 5))
                total.input += input
                total.output += output
                total.cacheRead += cacheRead
                total.cacheCreation += cacheCreation
                total.cost += TokenPricing.cost(model: model, input: input, output: output,
                                                cacheRead: cacheRead, cacheCreation: cacheCreation)
            case SQLITE_DONE:
                return total
            default:
                return nil
            }
        }
    }
}

/// Anthropic subscription pricing (per-MTok USD, verified 2026-07-22 against the
/// Claude API pricing reference). These estimate the API-list-price VALUE of
/// local usage; they are not amounts billed on a subscription plan. Cache-write
/// is the 5-minute rate (1.25x input); cache-read is 0.1x input.
/// Sonnet 5 uses the standard $3/$15 (introductory $2/$10 runs through
/// 2026-08-31); using standard keeps the estimate stable past the intro window.
enum TokenPricing {
    struct Rates: Sendable, Equatable {
        let input: Double
        let output: Double
        let cacheWrite: Double
        let cacheRead: Double
        init(_ input: Double, _ output: Double, _ cacheWrite: Double, _ cacheRead: Double) {
            self.input = input; self.output = output
            self.cacheWrite = cacheWrite; self.cacheRead = cacheRead
        }
    }

    private static let fable = Rates(10.00, 50.00, 12.50, 1.00)
    private static let opus = Rates(5.00, 25.00, 6.25, 0.50)
    private static let sonnet = Rates(3.00, 15.00, 3.75, 0.30)
    private static let haiku = Rates(1.00, 5.00, 1.25, 0.10)

    /// Array, not Dictionary: prefix matching must return the FIRST match in
    /// declaration order, same as Python's insertion-ordered dict iteration.
    private static let table: [(key: String, rates: Rates)] = [
        ("claude-fable-5", fable),
        ("claude-mythos-5", fable),
        ("claude-opus-4-8", opus),
        ("claude-opus-4-7", opus),
        ("claude-opus-4-6", opus),
        ("claude-opus-4-5", opus),
        ("claude-sonnet-5", sonnet),
        ("claude-sonnet-4-6", sonnet),
        ("claude-sonnet-4-5", sonnet),
        ("claude-haiku-4-5", haiku),
        ("claude-haiku-4-6", haiku),
    ]

    /// exact match -> hasPrefix -> family substring fallback -> nil.
    static func rates(for model: String?) -> Rates? {
        // Python `if not model` treats "" like None; keep that behavior.
        guard let model, !model.isEmpty else { return nil }
        for entry in table where entry.key == model { return entry.rates }
        for entry in table where model.hasPrefix(entry.key) { return entry.rates }
        let m = model.lowercased()
        if m.contains("fable") || m.contains("mythos") { return fable }
        if m.contains("opus") { return opus }
        if m.contains("sonnet") { return sonnet }
        if m.contains("haiku") { return haiku }
        return nil
    }

    static func cost(model: String?, input: Int, output: Int,
                            cacheRead: Int, cacheCreation: Int) -> Double {
        guard let r = rates(for: model) else { return 0 }
        return (Double(input) * r.input
            + Double(output) * r.output
            + Double(cacheRead) * r.cacheRead
            + Double(cacheCreation) * r.cacheWrite) / 1_000_000
    }
}


// Native port of the external Python scanner.py. Parses Claude Code's JSONL
// transcripts under ~/.claude/projects and keeps the activity database up to date,
// which TokenStatsDB reads. Bundling this removes the app's dependency on a
// Python tool + a machine-specific repo path, so token/cost stats work on any Mac.
//
// Memory and cost (rewritten 2026-10-31 after the app grew to 10 GB):
//  - Incremental: processed_files remembers each file's size + mtime. A scan
//    only re-parses files that are new or changed, and drops rows for files
//    that disappeared. Each turn row carries its source_path so one file's rows
//    can be replaced without touching the rest.
//  - Streaming: files are read in 1 MB chunks and split on newlines; a whole
//    transcript (some are 200 MB) is never held in memory.
//  - autoreleasepool around every line: JSONSerialization returns autoreleased
//    Foundation objects, and the scan runs as one long job on a background
//    thread whose pool would otherwise not drain until the whole scan ended.
//  - Sessions: per-file session summaries live in file_sessions; the sessions
//    table is recomputed from them with SQL at the end of each scan.
//
// Parity notes with scanner.py:
//  - Only `assistant` records with non-zero usage become turns.
//  - tool_name = first content item whose type == "tool_use".
//  - The original tables keep their original columns so the standalone
//    dashboard keeps working; new columns/tables are additive.

private let SQLITE_TRANSIENT_SCANNER = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// One in-process gate for the activity database. The scanner holds it for a whole
/// scan; TokenStatsDB only reads when it can take it at once and otherwise
/// keeps its previous stats. Without it, the reader's own connection opening
/// and closing the same file mid-scan made the scanner's BEGIN IMMEDIATE fail
/// with SQLITE_IOERR_LOCK (code 3850, errno EBADF) on every app launch
/// (seen 2026-10-31). Other processes are unaffected: they hold their own fds.
enum UsageDBGate {
    static let lock = NSLock()
}

struct TranscriptScanner: Sendable {
    struct Summary: Sendable, Equatable {
        /// Transcript files on disk.
        let files: Int
        /// Turns / sessions now in the DB (all files, not just re-parsed ones).
        let turns: Int
        let sessions: Int
        /// Files re-parsed this scan (new or changed).
        let changedFiles: Int
        /// Files whose rows were dropped because they no longer exist.
        let removedFiles: Int
    }

    enum ScanError: Error, Equatable {
        case open(Int32)
        case sql(String)
    }

    let projectsDir: String
    let dbPath: String

    init(projectsDir: String = ClaudeActivityPaths.projects,
                dbPath: String = ClaudeActivityPaths.database) {
        self.projectsDir = projectsDir
        self.dbPath = dbPath
    }

    // MARK: - Per-file, per-session aggregate (for file_sessions)

    private struct SessionAgg {
        var projectName: String
        var firstTS: String
        var lastTS: String
        var gitBranch: String
        var model: String?
        var input = 0, output = 0, cacheRead = 0, cacheCreation = 0, turns = 0
    }

    private struct FileInfo {
        let path: String
        let mtime: Double
        let size: Int64
    }

    /// Commit after this many re-parsed files so a reader never waits long and
    /// an interrupted first scan keeps most of its progress.
    private static let filesPerCommit = 50

    @discardableResult
    func scan() throws -> Summary {
        UsageDBGate.lock.lock()
        defer { UsageDBGate.lock.unlock() }

        // Ensure the parent dir exists (fresh Mac may lack ~/.claude).
        let dbURL = URL(fileURLWithPath: dbPath)
        try? FileManager.default.createDirectory(at: dbURL.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)

        var db: OpaquePointer?
        let rc = sqlite3_open_v2(dbPath, &db,
                                 SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil)
        guard rc == SQLITE_OK, let db else {
            sqlite3_close(db)
            throw ScanError.open(rc)
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 5000)

        try exec(db, Self.schemaSQL)
        try migrate(db)

        let files = Self.jsonlFiles(in: projectsDir)
        let known = try loadProcessed(db)
        let onDisk = Set(files.map(\.path))
        let removed = known.keys.filter { !onDisk.contains($0) }.sorted()
        let changed = files.filter { f in
            guard let k = known[f.path] else { return true }
            return k.mtime != f.mtime || k.size != f.size
        }

        let turnStmt = try prepare(db, """
            INSERT INTO turns (session_id, timestamp, model, input_tokens, output_tokens,
                               cache_read_tokens, cache_creation_tokens, tool_name, cwd, source_path,
                               dedup_key)
            VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11)
            """)
        let fileStmt = try prepare(db, """
            INSERT OR REPLACE INTO processed_files (path, mtime, lines, size) VALUES (?1, ?2, ?3, ?4)
            """)
        let fsStmt = try prepare(db, """
            INSERT INTO file_sessions (path, session_id, project_name, first_timestamp,
                                       last_timestamp, git_branch, model, input_tokens,
                                       output_tokens, cache_read_tokens, cache_creation_tokens,
                                       turn_count)
            VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12)
            """)
        let delTurns = try prepare(db, "DELETE FROM turns WHERE source_path = ?1")
        let delFS = try prepare(db, "DELETE FROM file_sessions WHERE path = ?1")
        let delFile = try prepare(db, "DELETE FROM processed_files WHERE path = ?1")
        defer {
            for s in [turnStmt, fileStmt, fsStmt, delTurns, delFS, delFile] { sqlite3_finalize(s) }
        }

        func forget(_ path: String) throws {
            for s in [delTurns, delFS, delFile] {
                sqlite3_reset(s); sqlite3_clear_bindings(s)
                sqlite3_bind_text(s, 1, path, -1, SQLITE_TRANSIENT_SCANNER)
                if sqlite3_step(s) != SQLITE_DONE { throw ScanError.sql(lastError(db)) }
            }
        }

        var inTxn = false
        do {
            try exec(db, "BEGIN IMMEDIATE"); inTxn = true
            for path in removed { try forget(path) }

            for (i, f) in changed.enumerated() {
                try forget(f.path)
                let lineCount = try parseFile(f.path, turnStmt: turnStmt, fsStmt: fsStmt, db: db)
                sqlite3_reset(fileStmt); sqlite3_clear_bindings(fileStmt)
                sqlite3_bind_text(fileStmt, 1, f.path, -1, SQLITE_TRANSIENT_SCANNER)
                sqlite3_bind_double(fileStmt, 2, f.mtime)
                sqlite3_bind_int64(fileStmt, 3, Int64(lineCount))
                sqlite3_bind_int64(fileStmt, 4, f.size)
                if sqlite3_step(fileStmt) != SQLITE_DONE { throw ScanError.sql(lastError(db)) }

                if (i + 1) % Self.filesPerCommit == 0 {
                    try exec(db, "COMMIT"); inTxn = false
                    try exec(db, "BEGIN IMMEDIATE"); inTxn = true
                }
            }

            if !changed.isEmpty || !removed.isEmpty {
                try exec(db, Self.rebuildSessionsSQL)
            }
            try exec(db, "COMMIT"); inTxn = false
        } catch {
            if inTxn { try? exec(db, "ROLLBACK") }
            throw error
        }

        return Summary(files: files.count,
                       turns: try count(db, "SELECT COUNT(*) FROM turns"),
                       sessions: try count(db, "SELECT COUNT(*) FROM sessions"),
                       changedFiles: changed.count,
                       removedFiles: removed.count)
    }

    // MARK: - Schema migration

    /// Older DBs (and the Python scanner's) have turns without source_path and
    /// processed_files without size. Add the columns, and because existing turn
    /// rows cannot be tied back to a file, clear the derived data once so this
    /// scan rebuilds it.
    private func migrate(_ db: OpaquePointer) throws {
        if !(try columns(db, "turns").contains("source_path")) {
            try exec(db, """
                ALTER TABLE turns ADD COLUMN source_path TEXT;
                DELETE FROM turns; DELETE FROM sessions; DELETE FROM processed_files;
                DELETE FROM file_sessions;
                """)
        }
        if !(try columns(db, "processed_files").contains("size")) {
            try exec(db, "ALTER TABLE processed_files ADD COLUMN size INTEGER; DELETE FROM processed_files;")
        }
        // Claude Code writes one line per content block, each repeating the
        // same message id, request id and usage; resumed sessions copy old
        // lines into new files. Without a key every repeat was counted again
        // (about 2.2x on real data, 2026-12-11). Old rows have no key, so
        // clear the derived data once and rebuild.
        if !(try columns(db, "turns").contains("dedup_key")) {
            try exec(db, """
                ALTER TABLE turns ADD COLUMN dedup_key TEXT;
                DELETE FROM turns; DELETE FROM sessions; DELETE FROM processed_files;
                DELETE FROM file_sessions;
                """)
        }
        try exec(db, "CREATE INDEX IF NOT EXISTS idx_turns_source ON turns(source_path);")
        try exec(db, "CREATE INDEX IF NOT EXISTS idx_turns_dedup ON turns(dedup_key);")
    }

    private func columns(_ db: OpaquePointer, _ table: String) throws -> Set<String> {
        let stmt = try prepare(db, "PRAGMA table_info(\(table))")
        defer { sqlite3_finalize(stmt) }
        var out = Set<String>()
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let c = sqlite3_column_text(stmt, 1) { out.insert(String(cString: c)) }
        }
        return out
    }

    private func loadProcessed(_ db: OpaquePointer) throws -> [String: (mtime: Double, size: Int64)] {
        let stmt = try prepare(db, "SELECT path, mtime, size FROM processed_files")
        defer { sqlite3_finalize(stmt) }
        var out: [String: (mtime: Double, size: Int64)] = [:]
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let c = sqlite3_column_text(stmt, 0) else { continue }
            let size = sqlite3_column_type(stmt, 2) == SQLITE_NULL ? -1 : sqlite3_column_int64(stmt, 2)
            out[String(cString: c)] = (sqlite3_column_double(stmt, 1), size)
        }
        return out
    }

    private func count(_ db: OpaquePointer, _ sql: String) throws -> Int {
        let stmt = try prepare(db, sql)
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW else { throw ScanError.sql(lastError(db)) }
        return Int(sqlite3_column_int64(stmt, 0))
    }

    // MARK: - Parsing

    /// Streams one file line by line, inserting its turns as it goes and its
    /// per-session summaries at the end. Returns the line count.
    private func parseFile(_ path: String, turnStmt: OpaquePointer, fsStmt: OpaquePointer,
                           db: OpaquePointer) throws -> Int {
        var sessions: [String: SessionAgg] = [:]
        var order: [String] = []
        var seen = Set<String>()
        var lineCount = 0
        var insertError: Error?

        Self.forEachLine(path) { lineData in
            lineCount += 1
            autoreleasepool {
                do {
                    try handleLine(lineData, path: path, sessions: &sessions, order: &order,
                                   seen: &seen, turnStmt: turnStmt)
                } catch {
                    if insertError == nil { insertError = error }
                }
            }
            return insertError == nil
        }
        if let insertError { throw insertError }

        for sid in order {
            guard let a = sessions[sid] else { continue }
            sqlite3_reset(fsStmt); sqlite3_clear_bindings(fsStmt)
            sqlite3_bind_text(fsStmt, 1, path, -1, SQLITE_TRANSIENT_SCANNER)
            sqlite3_bind_text(fsStmt, 2, sid, -1, SQLITE_TRANSIENT_SCANNER)
            sqlite3_bind_text(fsStmt, 3, a.projectName, -1, SQLITE_TRANSIENT_SCANNER)
            sqlite3_bind_text(fsStmt, 4, a.firstTS, -1, SQLITE_TRANSIENT_SCANNER)
            sqlite3_bind_text(fsStmt, 5, a.lastTS, -1, SQLITE_TRANSIENT_SCANNER)
            sqlite3_bind_text(fsStmt, 6, a.gitBranch, -1, SQLITE_TRANSIENT_SCANNER)
            if let m = a.model { sqlite3_bind_text(fsStmt, 7, m, -1, SQLITE_TRANSIENT_SCANNER) }
            else { sqlite3_bind_null(fsStmt, 7) }
            sqlite3_bind_int64(fsStmt, 8, Int64(a.input))
            sqlite3_bind_int64(fsStmt, 9, Int64(a.output))
            sqlite3_bind_int64(fsStmt, 10, Int64(a.cacheRead))
            sqlite3_bind_int64(fsStmt, 11, Int64(a.cacheCreation))
            sqlite3_bind_int64(fsStmt, 12, Int64(a.turns))
            if sqlite3_step(fsStmt) != SQLITE_DONE { throw ScanError.sql(lastError(db)) }
        }
        return lineCount
    }

    /// Calls `body` with each non-empty line (without the newline), reading the
    /// file in 1 MB chunks. Memory use is one chunk plus the longest line.
    /// `body` returns false to stop early.
    static func forEachLine(_ path: String, _ body: (Data) -> Bool) {
        guard let fh = FileHandle(forReadingAtPath: path) else { return }
        defer { try? fh.close() }
        var buffer = Data()
        var keepGoing = true
        while keepGoing {
            let chunk: Data? = autoreleasepool { try? fh.read(upToCount: 1 << 20) }
            guard let chunk, !chunk.isEmpty else { break }
            buffer.append(chunk)
            var lineStart = buffer.startIndex
            while keepGoing, let nl = buffer[lineStart...].firstIndex(of: 0x0A) {
                if nl > lineStart { keepGoing = body(buffer.subdata(in: lineStart..<nl)) }
                lineStart = buffer.index(after: nl)
            }
            // Keep only the unfinished tail; a fresh Data resets indices to 0.
            buffer = lineStart < buffer.endIndex ? buffer.subdata(in: lineStart..<buffer.endIndex) : Data()
        }
        if keepGoing && !buffer.isEmpty { _ = body(buffer) }
    }

    private func handleLine(_ lineData: Data, path: String,
                            sessions: inout [String: SessionAgg], order: inout [String],
                            seen: inout Set<String>, turnStmt: OpaquePointer) throws {
        guard let obj = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any]
        else { return }

        guard let type = obj["type"] as? String,
              type == "assistant" || type == "user",
              let sessionID = obj["sessionId"] as? String, !sessionID.isEmpty
        else { return }

        let timestamp = obj["timestamp"] as? String ?? ""
        let cwd = obj["cwd"] as? String ?? ""
        let gitBranch = obj["gitBranch"] as? String ?? ""

        // Session metadata from any record (user or assistant).
        if var agg = sessions[sessionID] {
            if !timestamp.isEmpty {
                if agg.firstTS.isEmpty || timestamp < agg.firstTS { agg.firstTS = timestamp }
                if agg.lastTS.isEmpty || timestamp > agg.lastTS { agg.lastTS = timestamp }
            }
            if !gitBranch.isEmpty && agg.gitBranch.isEmpty { agg.gitBranch = gitBranch }
            sessions[sessionID] = agg
        } else {
            sessions[sessionID] = SessionAgg(projectName: Self.projectName(fromCwd: cwd),
                                             firstTS: timestamp, lastTS: timestamp,
                                             gitBranch: gitBranch, model: nil)
            order.append(sessionID)
        }

        guard type == "assistant",
              let msg = obj["message"] as? [String: Any] else { return }
        let usage = msg["usage"] as? [String: Any] ?? [:]
        func tok(_ key: String) -> Int { (usage[key] as? NSNumber)?.intValue ?? 0 }
        let input = tok("input_tokens")
        let output = tok("output_tokens")
        let cacheRead = tok("cache_read_input_tokens")
        let cacheCreation = tok("cache_creation_input_tokens")
        if input + output + cacheRead + cacheCreation == 0 { return }  // skip empty turns

        // One API response = one turn, however many lines repeat it.
        let dedupKey = Self.dedupKey(message: msg, line: obj)
        if let dedupKey {
            guard seen.insert(dedupKey).inserted else { return }
        }

        let model = msg["model"] as? String ?? ""
        var toolName: String?
        if let content = msg["content"] as? [Any] {
            for item in content {
                if let d = item as? [String: Any], d["type"] as? String == "tool_use" {
                    toolName = d["name"] as? String
                    break
                }
            }
        }

        try insertTurn(turnStmt, Turn(sessionID: sessionID, timestamp: timestamp, model: model,
                                      input: input, output: output, cacheRead: cacheRead,
                                      cacheCreation: cacheCreation, toolName: toolName, cwd: cwd,
                                      dedupKey: dedupKey),
                       sourcePath: path)

        var agg = sessions[sessionID]!
        agg.input += input; agg.output += output
        agg.cacheRead += cacheRead; agg.cacheCreation += cacheCreation
        agg.turns += 1
        if !model.isEmpty { agg.model = model }
        sessions[sessionID] = agg
    }

    private struct Turn {
        let sessionID: String, timestamp: String, model: String
        let input: Int, output: Int, cacheRead: Int, cacheCreation: Int
        let toolName: String?, cwd: String
        let dedupKey: String?
    }

    /// "<message id>|<request id>", or nil when the line has no message id
    /// (then the turn is never merged with another).
    static func dedupKey(message: [String: Any], line: [String: Any]) -> String? {
        guard let id = message["id"] as? String, !id.isEmpty else { return nil }
        return id + "|" + (line["requestId"] as? String ?? "")
    }

    // MARK: - Writes

    private func insertTurn(_ stmt: OpaquePointer, _ t: Turn, sourcePath: String) throws {
        sqlite3_reset(stmt); sqlite3_clear_bindings(stmt)
        sqlite3_bind_text(stmt, 1, t.sessionID, -1, SQLITE_TRANSIENT_SCANNER)
        sqlite3_bind_text(stmt, 2, t.timestamp, -1, SQLITE_TRANSIENT_SCANNER)
        sqlite3_bind_text(stmt, 3, t.model, -1, SQLITE_TRANSIENT_SCANNER)
        sqlite3_bind_int64(stmt, 4, Int64(t.input))
        sqlite3_bind_int64(stmt, 5, Int64(t.output))
        sqlite3_bind_int64(stmt, 6, Int64(t.cacheRead))
        sqlite3_bind_int64(stmt, 7, Int64(t.cacheCreation))
        if let name = t.toolName { sqlite3_bind_text(stmt, 8, name, -1, SQLITE_TRANSIENT_SCANNER) }
        else { sqlite3_bind_null(stmt, 8) }
        sqlite3_bind_text(stmt, 9, t.cwd, -1, SQLITE_TRANSIENT_SCANNER)
        sqlite3_bind_text(stmt, 10, sourcePath, -1, SQLITE_TRANSIENT_SCANNER)
        if let k = t.dedupKey { sqlite3_bind_text(stmt, 11, k, -1, SQLITE_TRANSIENT_SCANNER) }
        else { sqlite3_bind_null(stmt, 11) }
        if sqlite3_step(stmt) != SQLITE_DONE { throw ScanError.sql("turn insert failed") }
    }

    // MARK: - Helpers

    static func projectName(fromCwd cwd: String) -> String {
        if cwd.isEmpty { return "unknown" }
        let parts = cwd.replacingOccurrences(of: "\\", with: "/")
            .split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        if parts.count >= 2 { return parts.suffix(2).joined(separator: "/") }
        return parts.last ?? "unknown"
    }

    private static func jsonlFiles(in dir: String) -> [FileInfo] {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
        guard let en = fm.enumerator(at: URL(fileURLWithPath: dir),
                                     includingPropertiesForKeys: keys,
                                     options: [.skipsHiddenFiles]) else { return [] }
        var out: [FileInfo] = []
        for case let url as URL in en where url.pathExtension == "jsonl" {
            // Size/mtime of the file itself, following a symlink if there is one.
            let v = try? url.resolvingSymlinksInPath().resourceValues(forKeys: Set(keys))
            out.append(FileInfo(path: url.path,
                                mtime: v?.contentModificationDate?.timeIntervalSince1970 ?? 0,
                                size: Int64(v?.fileSize ?? 0)))
        }
        out.sort { $0.path < $1.path }
        return out
    }

    private func exec(_ db: OpaquePointer, _ sql: String) throws {
        var err: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &err) != SQLITE_OK {
            let msg = err.map { String(cString: $0) } ?? "unknown"
            sqlite3_free(err)
            throw ScanError.sql("\(msg) [\(codes(db))] in: \(sql.prefix(40))")
        }
    }

    private func prepare(_ db: OpaquePointer, _ sql: String) throws -> OpaquePointer {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw ScanError.sql(lastError(db))
        }
        return stmt
    }

    private func lastError(_ db: OpaquePointer) -> String {
        "\(String(cString: sqlite3_errmsg(db))) [\(codes(db))]"
    }

    /// Extended SQLite code + OS errno, so a log line like "disk I/O error"
    /// says which I/O call failed and why.
    private func codes(_ db: OpaquePointer) -> String {
        "code \(sqlite3_extended_errcode(db)), errno \(sqlite3_system_errno(db))"
    }

    private static let schemaSQL = """
        CREATE TABLE IF NOT EXISTS sessions (
            session_id      TEXT PRIMARY KEY,
            project_name    TEXT,
            first_timestamp TEXT,
            last_timestamp  TEXT,
            git_branch      TEXT,
            total_input_tokens      INTEGER DEFAULT 0,
            total_output_tokens     INTEGER DEFAULT 0,
            total_cache_read        INTEGER DEFAULT 0,
            total_cache_creation    INTEGER DEFAULT 0,
            model           TEXT,
            turn_count      INTEGER DEFAULT 0
        );
        CREATE TABLE IF NOT EXISTS turns (
            id                      INTEGER PRIMARY KEY AUTOINCREMENT,
            session_id              TEXT,
            timestamp               TEXT,
            model                   TEXT,
            input_tokens            INTEGER DEFAULT 0,
            output_tokens           INTEGER DEFAULT 0,
            cache_read_tokens       INTEGER DEFAULT 0,
            cache_creation_tokens   INTEGER DEFAULT 0,
            tool_name               TEXT,
            cwd                     TEXT
        );
        CREATE TABLE IF NOT EXISTS processed_files (
            path    TEXT PRIMARY KEY,
            mtime   REAL,
            lines   INTEGER
        );
        CREATE INDEX IF NOT EXISTS idx_turns_session ON turns(session_id);
        CREATE INDEX IF NOT EXISTS idx_turns_timestamp ON turns(timestamp);
        CREATE INDEX IF NOT EXISTS idx_sessions_first ON sessions(first_timestamp);
        CREATE TABLE IF NOT EXISTS file_sessions (
            path            TEXT,
            session_id      TEXT,
            project_name    TEXT,
            first_timestamp TEXT,
            last_timestamp  TEXT,
            git_branch      TEXT,
            model           TEXT,
            input_tokens            INTEGER DEFAULT 0,
            output_tokens           INTEGER DEFAULT 0,
            cache_read_tokens       INTEGER DEFAULT 0,
            cache_creation_tokens   INTEGER DEFAULT 0,
            turn_count      INTEGER DEFAULT 0,
            PRIMARY KEY (path, session_id)
        );
        CREATE INDEX IF NOT EXISTS idx_file_sessions_sid ON file_sessions(session_id, path);
        """

    /// Same rules the old one-pass aggregate used, applied across files in
    /// path order: project name from the first file that saw the session,
    /// earliest/latest non-empty timestamps, first non-empty git branch, model
    /// from the last file that recorded one, token and turn sums.
    private static let rebuildSessionsSQL = """
        DELETE FROM sessions;
        INSERT INTO sessions (session_id, project_name, first_timestamp, last_timestamp,
                              git_branch, total_input_tokens, total_output_tokens,
                              total_cache_read, total_cache_creation, model, turn_count)
        SELECT s.session_id,
               (SELECT f.project_name FROM file_sessions f
                 WHERE f.session_id = s.session_id ORDER BY f.path LIMIT 1),
               COALESCE(MIN(NULLIF(s.first_timestamp, '')), ''),
               COALESCE(MAX(NULLIF(s.last_timestamp, '')), ''),
               COALESCE((SELECT f.git_branch FROM file_sessions f
                 WHERE f.session_id = s.session_id AND f.git_branch <> ''
                 ORDER BY f.path LIMIT 1), ''),
               SUM(s.input_tokens), SUM(s.output_tokens),
               SUM(s.cache_read_tokens), SUM(s.cache_creation_tokens),
               (SELECT f.model FROM file_sessions f
                 WHERE f.session_id = s.session_id AND f.model IS NOT NULL AND f.model <> ''
                 ORDER BY f.path DESC LIMIT 1),
               SUM(s.turn_count)
        FROM file_sessions s
        GROUP BY s.session_id;
        """
}

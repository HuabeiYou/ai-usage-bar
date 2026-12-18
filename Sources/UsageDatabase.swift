import Darwin
import Foundation
import SQLite3
import os

struct RawParsedEvent: Sendable {
    let ts: Double
    let dedupKey: String
    let model: String
    let promptTokens: Int
    let inp: Int
    let cr: Int
    let cw: Int
    let cw5m: Int
    let cw1h: Int
    let out: Int

    // A response can be indexed before its matching snapshot arrives. Replace
    // that earlier row even if the reported event now uses the snapshot time.
    var responseTs: Double? = nil
    var replacementStart: Double { min(ts, responseTs ?? ts) }
}

struct CollectedEventRow: Sendable {
    let sourceKey: String
    let ts: Double
    let dedupKey: String
    let model: String
    let promptTokens: Int
    let inp: Int
    let cr: Int
    let cw: Int
    let cw5m: Int
    let cw1h: Int
    let out: Int
}

struct MissingZstdError: Error, LocalizedError {
    var errorDescription: String? { "zstd not available to read .jsonl.zst" }
}

enum UsageDatabaseError: Error, LocalizedError {
    case sqlite(String)

    var errorDescription: String? {
        switch self {
        case .sqlite(let msg): msg
        }
    }
}

private let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

private struct FileFingerprint: Equatable, Sendable {
    let ino: Int64
    let mtimeNs: Int64
    let size: Int64

    var mtimeSecs: Double {
        Double(mtimeNs) / 1_000_000_000.0
    }
}

private enum StatResult {
    case success(FileFingerprint)
    case failure(Int32)
}

private func statFingerprint(_ path: String) -> StatResult {
    var st = stat()
    if stat(path, &st) != 0 {
        return .failure(errno)
    }
    let mtimeNs = Int64(st.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(st.st_mtimespec.tv_nsec)
    return .success(FileFingerprint(
        ino: Int64(bitPattern: UInt64(st.st_ino)),
        mtimeNs: mtimeNs,
        size: Int64(st.st_size)
    ))
}

private struct DirtyFileItem: Sendable {
    let skey: String
    let path: String
    let fp: FileFingerprint
}

private struct ParseFileOutcome: Sendable {
    let item: DirtyFileItem
    let events: [RawParsedEvent]?
    let fpAfter: FileFingerprint?
    let missingZstd: Bool
    let failed: Bool
}

private func parseDirtyFile(
    _ item: DirtyFileItem,
    parser: @Sendable (String) throws -> [RawParsedEvent]
) -> ParseFileOutcome {
    do {
        let events = try parser(item.path)
        guard case .success(let fpAfter) = statFingerprint(item.path) else {
            return ParseFileOutcome(item: item, events: nil, fpAfter: nil, missingZstd: false, failed: true)
        }
        return ParseFileOutcome(item: item, events: events, fpAfter: fpAfter, missingZstd: false, failed: false)
    } catch is MissingZstdError {
        return ParseFileOutcome(item: item, events: nil, fpAfter: nil, missingZstd: true, failed: true)
    } catch {
        return ParseFileOutcome(item: item, events: nil, fpAfter: nil, missingZstd: false, failed: true)
    }
}

enum UsageDatabase {
    static let schemaVersion: Int32 = 3
    static let commitBatchSize = 200
    static let activeFileQuietSecs: Double = 5.0

    // Parser changes can alter the events in an unchanged log. Version the cache
    // independently of the database schema so older readers can still open it.
    private static func parserVersion(for tool: String) -> Int32 {
        switch tool {
        case "codex", "agy": 1
        default: 0
        }
    }

    private static let initLock = OSAllocatedUnfairLock()
    private static let warningsLock = OSAllocatedUnfairLock<[String: String]>(initialState: [:])

    static func setScanWarning(tool: String, message: String?) {
        warningsLock.withLock { map in
            if let message, !message.isEmpty {
                map[tool] = message
            } else {
                map.removeValue(forKey: tool)
            }
        }
    }

    static func scanWarning(tool: String) -> String? {
        warningsLock.withLock { $0[tool] }
    }

    static func fileSourceKey(tool: String, path: String) -> String {
        if tool == "codex" {
            let base = (path as NSString).lastPathComponent
            if base.hasSuffix(".zst") {
                return String(base.dropLast(4))
            }
            return base
        }
        return path
    }

    static func dbSizeBytes(config: BackendConfig = .standard) -> Int64 {
        var total: Int64 = 0
        for suffix in ["", "-wal", "-shm"] {
            var st = stat()
            if stat(config.scanDBPath + suffix, &st) == 0 {
                total += Int64(st.st_size)
            }
        }
        return total
    }

    // MARK: - Low-level SQLite Helpers (NUL-byte safe for Agy dedup_key)

    private static func exec(_ db: OpaquePointer, _ sql: String) throws {
        var errMsg: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(db, sql, nil, nil, &errMsg)
        if rc != SQLITE_OK {
            let msg = errMsg.map { String(cString: $0) } ?? String(cString: sqlite3_errmsg(db))
            if let errMsg { sqlite3_free(errMsg) }
            throw UsageDatabaseError.sqlite("SQLite error (\(rc)): \(msg)")
        }
    }

    private static func prepare(_ db: OpaquePointer, _ sql: String) throws -> OpaquePointer {
        var stmt: OpaquePointer?
        let rc = sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
        guard rc == SQLITE_OK, let stmt else {
            throw UsageDatabaseError.sqlite("SQLite prepare failed (\(rc)): \(String(cString: sqlite3_errmsg(db)))")
        }
        return stmt
    }

    private static func bindText(_ stmt: OpaquePointer, _ index: Int32, _ value: String) {
        let utf8 = Array(value.utf8)
        if utf8.isEmpty {
            sqlite3_bind_text(stmt, index, "", 0, sqliteTransient)
        } else {
            utf8.withUnsafeBytes { buf in
                let ptr = buf.baseAddress!.assumingMemoryBound(to: CChar.self)
                sqlite3_bind_text(stmt, index, ptr, Int32(utf8.count), sqliteTransient)
            }
        }
    }

    private static func columnString(_ stmt: OpaquePointer, _ col: Int32) -> String {
        guard let ptr = sqlite3_column_text(stmt, col) else { return "" }
        let len = Int(sqlite3_column_bytes(stmt, col))
        if len <= 0 { return "" }
        let buf = UnsafeBufferPointer(start: ptr, count: len)
        return String(decoding: buf, as: UTF8.self)
    }

    private static func queryUserVersion(_ db: OpaquePointer) throws -> Int32 {
        let stmt = try prepare(db, "PRAGMA user_version")
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW else {
            throw UsageDatabaseError.sqlite("Failed to read user_version")
        }
        return sqlite3_column_int(stmt, 0)
    }

    // MARK: - Open & Migrate

    private static func migrateLegacyDBIfNeeded(config: BackendConfig) {
        let fm = FileManager.default
        guard !fm.fileExists(atPath: config.scanDBPath),
              fm.fileExists(atPath: config.legacyScanDBPath) else {
            return
        }
        var oldDB: OpaquePointer?
        if sqlite3_open_v2(config.legacyScanDBPath, &oldDB, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK, let oldDB {
            _ = try? exec(oldDB, "PRAGMA busy_timeout = 5000")
            _ = try? exec(oldDB, "PRAGMA wal_checkpoint(TRUNCATE)")
            sqlite3_close(oldDB)
        }
        try? fm.createDirectory(atPath: config.dataDir, withIntermediateDirectories: true)
        if rename(config.legacyScanDBPath, config.scanDBPath) == 0 {
            for suffix in ["-wal", "-shm"] {
                let sidecar = config.legacyScanDBPath + suffix
                if fm.fileExists(atPath: sidecar) {
                    unlink(sidecar)
                }
            }
        }
    }

    static func openDB(config: BackendConfig = .standard) throws -> OpaquePointer {
        try FileManager.default.createDirectory(atPath: config.dataDir, withIntermediateDirectories: true)

        initLock.lock()
        defer { initLock.unlock() }
        do {
            migrateLegacyDBIfNeeded(config: config)
            let created = !FileManager.default.fileExists(atPath: config.scanDBPath)

            var db: OpaquePointer?
            let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
            let rc = sqlite3_open_v2(config.scanDBPath, &db, flags, nil)
            guard rc == SQLITE_OK, let db else {
                let msg = db.map { String(cString: sqlite3_errmsg($0)) } ?? "open failed (\(rc))"
                if let db { sqlite3_close(db) }
                throw UsageDatabaseError.sqlite(msg)
            }

            if created {
                chmod(config.scanDBPath, S_IRUSR | S_IWUSR)
            }

            do {
                try exec(db, "PRAGMA busy_timeout = 30000")
                try exec(db, "PRAGMA foreign_keys = ON")
                try exec(db, "PRAGMA journal_mode = WAL")
                try exec(db, "PRAGMA synchronous = NORMAL")

                var ver = try queryUserVersion(db)
                if ver != schemaVersion {
                    try exec(db, "BEGIN IMMEDIATE")
                    do {
                        ver = try queryUserVersion(db)
                        if ver == 2 {
                            try migrateV2ToV3(db)
                        } else if ver == 0 {
                            var existingTables = Set<String>()
                            let tStmt = try prepare(db, "SELECT name FROM sqlite_master WHERE type='table'")
                            defer { sqlite3_finalize(tStmt) }
                            while sqlite3_step(tStmt) == SQLITE_ROW {
                                existingTables.insert(columnString(tStmt, 0))
                            }
                            if existingTables.contains("files") || existingTables.contains("events") {
                                throw UsageDatabaseError.sqlite("Refusing to overwrite unversioned non-empty usage database")
                            }
                            try exec(db, """
                                CREATE TABLE files (
                                    id INTEGER PRIMARY KEY,
                                    tool TEXT NOT NULL,
                                    source_key TEXT NOT NULL,
                                    path TEXT NOT NULL,
                                    ino INTEGER NOT NULL,
                                    mtime_ns INTEGER NOT NULL,
                                    size INTEGER NOT NULL,
                                    min_ts REAL,
                                    max_ts REAL,
                                    UNIQUE (tool, source_key)
                                )
                                """)
                            try exec(db, """
                                CREATE TABLE events (
                                    file_id INTEGER NOT NULL,
                                    tool TEXT NOT NULL,
                                    ts REAL NOT NULL,
                                    dedup_key TEXT,
                                    model TEXT NOT NULL,
                                    prompt_tokens INTEGER NOT NULL,
                                    inp INTEGER NOT NULL,
                                    cr INTEGER NOT NULL,
                                    cw INTEGER NOT NULL,
                                    cw5m INTEGER NOT NULL,
                                    cw1h INTEGER NOT NULL,
                                    out INTEGER NOT NULL,
                                    FOREIGN KEY (file_id) REFERENCES files(id) ON DELETE CASCADE
                                )
                                """)
                            try exec(db, "CREATE INDEX idx_events_tool_ts ON events(tool, ts)")
                            try exec(db, "CREATE INDEX idx_events_file_id ON events(file_id)")
                            try exec(db, "PRAGMA user_version = \(schemaVersion)")
                        } else if ver != schemaVersion {
                            throw UsageDatabaseError.sqlite("Unsupported usage.sqlite schema version \(ver)")
                        }
                        try exec(db, "COMMIT")
                    } catch {
                        _ = try? exec(db, "ROLLBACK")
                        throw error
                    }
                }
                try exec(db, """
                    CREATE TABLE IF NOT EXISTS file_parser_versions (
                        file_id INTEGER PRIMARY KEY REFERENCES files(id) ON DELETE CASCADE,
                        mtime_ns INTEGER NOT NULL,
                        version INTEGER NOT NULL
                    )
                    """)
                return db
            } catch {
                sqlite3_close(db)
                throw error
            }
        }
    }

    private static func migrateV2ToV3(_ db: OpaquePointer) throws {
        var cols = Set<String>()
        let cStmt = try prepare(db, "PRAGMA table_info(files)")
        defer { sqlite3_finalize(cStmt) }
        while sqlite3_step(cStmt) == SQLITE_ROW {
            cols.insert(columnString(cStmt, 1))
        }
        if !cols.contains("source_key") {
            try exec(db, "ALTER TABLE files ADD COLUMN source_key TEXT")
        }

        var seenKeys = Set<String>()
        var dupIDs: [Int64] = []
        var updates: [(String, Int64)] = []
        let rStmt = try prepare(db, "SELECT id, tool, path, mtime_ns FROM files ORDER BY mtime_ns DESC")
        defer { sqlite3_finalize(rStmt) }
        while sqlite3_step(rStmt) == SQLITE_ROW {
            let fid = sqlite3_column_int64(rStmt, 0)
            let ftool = columnString(rStmt, 1)
            let fpath = columnString(rStmt, 2)
            let skey = fileSourceKey(tool: ftool, path: fpath)
            let composite = "\(ftool)\0\(skey)"
            if seenKeys.contains(composite) {
                dupIDs.append(fid)
            } else {
                seenKeys.insert(composite)
                updates.append((skey, fid))
            }
        }
        if !dupIDs.isEmpty {
            let delStmt = try prepare(db, "DELETE FROM files WHERE id = ?")
            defer { sqlite3_finalize(delStmt) }
            for fid in dupIDs {
                sqlite3_reset(delStmt)
                sqlite3_bind_int64(delStmt, 1, fid)
                guard sqlite3_step(delStmt) == SQLITE_DONE else {
                    throw UsageDatabaseError.sqlite("v2->v3 dup delete failed")
                }
            }
        }
        if !updates.isEmpty {
            let updStmt = try prepare(db, "UPDATE files SET source_key = ? WHERE id = ?")
            defer { sqlite3_finalize(updStmt) }
            for (skey, fid) in updates {
                sqlite3_reset(updStmt)
                bindText(updStmt, 1, skey)
                sqlite3_bind_int64(updStmt, 2, fid)
                guard sqlite3_step(updStmt) == SQLITE_DONE else {
                    throw UsageDatabaseError.sqlite("v2->v3 source_key update failed")
                }
            }
        }
        try exec(db, "CREATE UNIQUE INDEX IF NOT EXISTS idx_files_tool_source_key ON files(tool, source_key)")
        try exec(db, "PRAGMA user_version = \(schemaVersion)")
    }

    // MARK: - Earliest Indexed Timestamp

    static func earliestIndexedTsByTool(config: BackendConfig = .standard) -> [String: Double] {
        guard FileManager.default.fileExists(atPath: config.scanDBPath) else { return [:] }
        guard let db = try? openDB(config: config) else { return [:] }
        defer { sqlite3_close(db) }
        var out: [String: Double] = [:]
        guard let stmt = try? prepare(db, "SELECT MIN(ts) FROM events WHERE tool = ?") else { return [:] }
        defer { sqlite3_finalize(stmt) }
        for tool in ["codex", "claude", "agy"] {
            sqlite3_reset(stmt)
            bindText(stmt, 1, tool)
            if sqlite3_step(stmt) == SQLITE_ROW, sqlite3_column_type(stmt, 0) != SQLITE_NULL {
                out[tool] = sqlite3_column_double(stmt, 0)
            }
        }
        return out
    }

    // MARK: - Incremental Scan + SQLite Upsert + Query

    static func streamToolEventsUncached(
        tool: String,
        paths: [String],
        cutoffTs: Double,
        parser: @Sendable (String) throws -> [RawParsedEvent],
        onRow: (CollectedEventRow) -> Void
    ) {
        var bestByKey: [String: (path: String, fp: FileFingerprint)] = [:]
        for path in paths {
            guard case .success(let fp) = statFingerprint(path) else { continue }
            let skey = fileSourceKey(tool: tool, path: path)
            if let prev = bestByKey[skey], fp.mtimeNs < prev.fp.mtimeNs {
                continue
            }
            bestByKey[skey] = (path, fp)
        }
        var skippedZst = 0
        for (skey, item) in bestByKey {
            if item.fp.mtimeSecs < cutoffTs { continue }
            do {
                for ev in try parser(item.path) where ev.ts >= cutoffTs {
                    onRow(CollectedEventRow(
                        sourceKey: skey,
                        ts: ev.ts,
                        dedupKey: ev.dedupKey,
                        model: ev.model,
                        promptTokens: ev.promptTokens,
                        inp: ev.inp,
                        cr: ev.cr,
                        cw: ev.cw,
                        cw5m: ev.cw5m,
                        cw1h: ev.cw1h,
                        out: ev.out
                    ))
                }
            } catch is MissingZstdError {
                skippedZst += 1
            } catch {
                continue
            }
        }
        if skippedZst > 0 {
            let noun = skippedZst == 1 ? "log" : "logs"
            setScanWarning(tool: tool, message: "\(skippedZst) archived \(noun) skipped (install zstd)")
        } else {
            setScanWarning(tool: tool, message: nil)
        }
    }

    static func collectToolEvents(
        tool: String,
        paths: [String],
        cutoffTs: Double,
        useCache: Bool = true,
        retentionDays: Int? = nil,
        config: BackendConfig = .standard,
        parser: @escaping @Sendable (String) throws -> [RawParsedEvent]
    ) -> [CollectedEventRow] {
        var rows: [CollectedEventRow] = []
        streamToolEvents(
            tool: tool,
            paths: paths,
            cutoffTs: cutoffTs,
            useCache: useCache,
            retentionDays: retentionDays,
            config: config,
            parser: parser
        ) { row in
            rows.append(row)
        }
        return rows
    }

    static func streamToolEvents(
        tool: String,
        paths: [String],
        cutoffTs: Double,
        useCache: Bool = true,
        retentionDays: Int? = nil,
        config: BackendConfig = .standard,
        parser: @escaping @Sendable (String) throws -> [RawParsedEvent],
        onRow: (CollectedEventRow) -> Void
    ) {
        setScanWarning(tool: tool, message: nil)
        let noCacheEnv = ProcessInfo.processInfo.environment["AI_USAGE_NO_SCAN_CACHE"]?.lowercased()
        if !useCache || noCacheEnv == "1" || noCacheEnv == "true" || noCacheEnv == "yes" {
            streamToolEventsUncached(tool: tool, paths: paths, cutoffTs: cutoffTs, parser: parser, onRow: onRow)
            return
        }

        try? FileManager.default.createDirectory(atPath: config.dataDir, withIntermediateDirectories: true)
        var lockFd: Int32 = -1
        let fd = open(config.scanLockPath, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
        if fd >= 0 {
            if flock(fd, LOCK_EX) == 0 {
                lockFd = fd
            } else {
                close(fd)
            }
        }
        defer {
            if lockFd >= 0 {
                flock(lockFd, LOCK_UN)
                close(lockFd)
            }
        }

        guard let db = try? openDB(config: config) else {
            streamToolEventsUncached(tool: tool, paths: paths, cutoffTs: cutoffTs, parser: parser, onRow: onRow)
            return
        }
        defer { sqlite3_close(db) }

        do {
            var cachedMeta: [String: FileFingerprint] = [:]
            var cachedAge: [String: Double] = [:]
            let version = parserVersion(for: tool)
            var outdated = Set<String>()

            let metaStmt = try prepare(db, """
                SELECT f.source_key, f.ino, f.mtime_ns, f.size, f.max_ts, v.version
                FROM files f LEFT JOIN file_parser_versions v ON v.file_id = f.id AND v.mtime_ns = f.mtime_ns
                WHERE f.tool = ?
                """)
            defer { sqlite3_finalize(metaStmt) }
            bindText(metaStmt, 1, tool)
            while sqlite3_step(metaStmt) == SQLITE_ROW {
                let skey = columnString(metaStmt, 0)
                let ino = sqlite3_column_int64(metaStmt, 1)
                let mtimeNs = sqlite3_column_int64(metaStmt, 2)
                let size = sqlite3_column_int64(metaStmt, 3)
                cachedMeta[skey] = FileFingerprint(ino: ino, mtimeNs: mtimeNs, size: size)
                if sqlite3_column_type(metaStmt, 4) != SQLITE_NULL {
                    cachedAge[skey] = sqlite3_column_double(metaStmt, 4)
                } else {
                    cachedAge[skey] = Double(mtimeNs) / 1_000_000_000.0
                }
                if sqlite3_column_int(metaStmt, 5) < version {
                    outdated.insert(skey)
                }
            }

            let now = Date().timeIntervalSince1970
            let diskKeys = Set(paths.map { fileSourceKey(tool: tool, path: $0) })
            var pruneKeys: [String] = []
            if let retDays = retentionDays, retDays > 0 {
                let retCutoff = now - Double(retDays) * 86_400.0
                for skey in cachedMeta.keys {
                    if !diskKeys.contains(skey) && (cachedAge[skey] ?? now) < retCutoff {
                        pruneKeys.append(skey)
                    }
                }
            }

            var liveKeys = Set<String>()
            var liveRows: [CollectedEventRow] = []
            var liveMinTs: [String: Double] = [:]
            var skippedZst = 0

            // Deduplicate colliding .jsonl / .jsonl.zst by newest mtime_ns.
            var bestByKey: [String: (path: String, fp: FileFingerprint)] = [:]
            for path in paths {
                let skey = fileSourceKey(tool: tool, path: path)
                switch statFingerprint(path) {
                case .success(let fp):
                    if let prev = bestByKey[skey], fp.mtimeNs < prev.fp.mtimeNs {
                        continue
                    }
                    bestByKey[skey] = (path, fp)
                case .failure(let err):
                    if err != ENOENT && cachedMeta[skey] != nil {
                        liveKeys.insert(skey)
                    }
                }
            }

            var dirtyItems: [DirtyFileItem] = []
            for (skey, item) in bestByKey {
                if cachedMeta[skey] == item.fp {
                    // Refresh only accessible files in the requested window. Keep
                    // indexed history for logs that a CLI already removed.
                    guard outdated.contains(skey),
                          max(cachedAge[skey] ?? 0, item.fp.mtimeSecs) >= cutoffTs else { continue }
                }
                if item.fp.mtimeSecs < cutoffTs && cachedMeta[skey] == nil {
                    continue
                }
                // Always re-parse files within window OR previously indexed files whose fingerprint changed (M3 fix).
                dirtyItems.append(DirtyFileItem(skey: skey, path: item.path, fp: item.fp))
            }

            struct UpsertItem {
                let skey: String
                let path: String
                let fp: FileFingerprint
                let events: [RawParsedEvent]
            }

            func commitBatch(prune: [String], upserts: [UpsertItem]) throws {
                guard !prune.isEmpty || !upserts.isEmpty else { return }
                try exec(db, "BEGIN IMMEDIATE")
                do {
                    if !prune.isEmpty {
                        let delPrune = try prepare(db, "DELETE FROM files WHERE tool = ? AND source_key = ?")
                        defer { sqlite3_finalize(delPrune) }
                        var seenPrune = Set<String>()
                        for k in prune where seenPrune.insert(k).inserted {
                            sqlite3_reset(delPrune)
                            bindText(delPrune, 1, tool)
                            bindText(delPrune, 2, k)
                            guard sqlite3_step(delPrune) == SQLITE_DONE else {
                                throw UsageDatabaseError.sqlite("Prune delete failed")
                            }
                        }
                    }

                    if !upserts.isEmpty {
                        let findOld = try prepare(db, "SELECT id FROM files WHERE tool = ? AND source_key = ?")
                        let markParsed = try prepare(db, """
                            INSERT OR REPLACE INTO file_parser_versions(file_id, mtime_ns, version) VALUES (?, ?, ?)
                            """)
                        // Events older than the file's earliest current event were dropped by the vendor
                        // (compaction, rewrite, truncation): keep them so history outlives the log. Newer
                        // ones are re-inserted from the fresh parse, so the two sets never overlap in time.
                        let delReplaced = try prepare(db, "DELETE FROM events WHERE file_id = ? AND ts >= ?")
                        let delPathDup = try prepare(db, "DELETE FROM files WHERE tool = ? AND path = ? AND id != ?")
                        let updFile = try prepare(db, "UPDATE files SET path = ?, ino = ?, mtime_ns = ?, size = ? WHERE id = ?")
                        let fixRange = try prepare(db, """
                            UPDATE files SET min_ts = (SELECT MIN(ts) FROM events WHERE file_id = ?1),
                                             max_ts = (SELECT MAX(ts) FROM events WHERE file_id = ?1)
                            WHERE id = ?1
                            """)
                        let delOld = try prepare(db, "DELETE FROM files WHERE tool = ? AND (source_key = ? OR path = ?)")
                        let insFile = try prepare(db, """
                            INSERT INTO files(tool, source_key, path, ino, mtime_ns, size, min_ts, max_ts)
                            VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                            """)
                        let insEvent = try prepare(db, """
                            INSERT INTO events(
                                file_id, tool, ts, dedup_key, model,
                                prompt_tokens, inp, cr, cw, cw5m, cw1h, out
                            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                            """)
                        defer {
                            sqlite3_finalize(findOld)
                            sqlite3_finalize(markParsed)
                            sqlite3_finalize(delReplaced)
                            sqlite3_finalize(delPathDup)
                            sqlite3_finalize(updFile)
                            sqlite3_finalize(fixRange)
                            sqlite3_finalize(delOld)
                            sqlite3_finalize(insFile)
                            sqlite3_finalize(insEvent)
                        }

                        for item in upserts {
                            guard case .success(let fpCommit) = statFingerprint(item.path) else {
                                liveKeys.insert(item.skey)
                                continue
                            }
                            if fpCommit != item.fp {
                                liveKeys.insert(item.skey)
                                liveMinTs[item.skey] = item.events.lazy.map(\.replacementStart).min() ?? .infinity
                                for ev in item.events where ev.ts >= cutoffTs {
                                    liveRows.append(CollectedEventRow(
                                        sourceKey: item.skey, ts: ev.ts, dedupKey: ev.dedupKey, model: ev.model,
                                        promptTokens: ev.promptTokens, inp: ev.inp, cr: ev.cr,
                                        cw: ev.cw, cw5m: ev.cw5m, cw1h: ev.cw1h, out: ev.out
                                    ))
                                }
                                continue
                            }

                            var minTs: Double? = nil
                            var maxTs: Double? = nil
                            for ev in item.events {
                                if minTs == nil || ev.ts < minTs! { minTs = ev.ts }
                                if maxTs == nil || ev.ts > maxTs! { maxTs = ev.ts }
                            }

                            sqlite3_reset(findOld)
                            bindText(findOld, 1, tool)
                            bindText(findOld, 2, item.skey)
                            let existingID: Int64? = sqlite3_step(findOld) == SQLITE_ROW
                                ? sqlite3_column_int64(findOld, 0) : nil

                            let fileID: Int64
                            if let existingID {
                                // Re-index in place, keeping events the file no longer contains.
                                // No events now (emptied file): keep everything indexed before.
                                if let replaceFrom = item.events.lazy.map(\.replacementStart).min() {
                                    sqlite3_reset(delReplaced)
                                    sqlite3_bind_int64(delReplaced, 1, existingID)
                                    sqlite3_bind_double(delReplaced, 2, replaceFrom)
                                    guard sqlite3_step(delReplaced) == SQLITE_DONE else {
                                        throw UsageDatabaseError.sqlite("Event replace failed")
                                    }
                                }

                                sqlite3_reset(delPathDup)
                                bindText(delPathDup, 1, tool)
                                bindText(delPathDup, 2, item.path)
                                sqlite3_bind_int64(delPathDup, 3, existingID)
                                guard sqlite3_step(delPathDup) == SQLITE_DONE else {
                                    throw UsageDatabaseError.sqlite("Duplicate path delete failed")
                                }

                                sqlite3_reset(updFile)
                                bindText(updFile, 1, item.path)
                                sqlite3_bind_int64(updFile, 2, item.fp.ino)
                                sqlite3_bind_int64(updFile, 3, item.fp.mtimeNs)
                                sqlite3_bind_int64(updFile, 4, item.fp.size)
                                sqlite3_bind_int64(updFile, 5, existingID)
                                guard sqlite3_step(updFile) == SQLITE_DONE else {
                                    throw UsageDatabaseError.sqlite("File update failed")
                                }
                                fileID = existingID
                            } else {
                                sqlite3_reset(delOld)
                                bindText(delOld, 1, tool)
                                bindText(delOld, 2, item.skey)
                                bindText(delOld, 3, item.path)
                                guard sqlite3_step(delOld) == SQLITE_DONE else {
                                    throw UsageDatabaseError.sqlite("File delete before upsert failed")
                                }

                                sqlite3_reset(insFile)
                                bindText(insFile, 1, tool)
                                bindText(insFile, 2, item.skey)
                                bindText(insFile, 3, item.path)
                                sqlite3_bind_int64(insFile, 4, item.fp.ino)
                                sqlite3_bind_int64(insFile, 5, item.fp.mtimeNs)
                                sqlite3_bind_int64(insFile, 6, item.fp.size)
                                if let minTs { sqlite3_bind_double(insFile, 7, minTs) } else { sqlite3_bind_null(insFile, 7) }
                                if let maxTs { sqlite3_bind_double(insFile, 8, maxTs) } else { sqlite3_bind_null(insFile, 8) }
                                guard sqlite3_step(insFile) == SQLITE_DONE else {
                                    throw UsageDatabaseError.sqlite("File insert failed")
                                }
                                fileID = sqlite3_last_insert_rowid(db)
                            }

                            for ev in item.events {
                                sqlite3_reset(insEvent)
                                sqlite3_bind_int64(insEvent, 1, fileID)
                                bindText(insEvent, 2, tool)
                                sqlite3_bind_double(insEvent, 3, ev.ts)
                                bindText(insEvent, 4, ev.dedupKey)
                                bindText(insEvent, 5, ev.model)
                                sqlite3_bind_int64(insEvent, 6, Int64(ev.promptTokens))
                                sqlite3_bind_int64(insEvent, 7, Int64(ev.inp))
                                sqlite3_bind_int64(insEvent, 8, Int64(ev.cr))
                                sqlite3_bind_int64(insEvent, 9, Int64(ev.cw))
                                sqlite3_bind_int64(insEvent, 10, Int64(ev.cw5m))
                                sqlite3_bind_int64(insEvent, 11, Int64(ev.cw1h))
                                sqlite3_bind_int64(insEvent, 12, Int64(ev.out))
                                guard sqlite3_step(insEvent) == SQLITE_DONE else {
                                    throw UsageDatabaseError.sqlite("Event insert failed")
                                }
                            }

                            if version > 0 {
                                sqlite3_reset(markParsed)
                                sqlite3_bind_int64(markParsed, 1, fileID)
                                sqlite3_bind_int64(markParsed, 2, item.fp.mtimeNs)
                                sqlite3_bind_int(markParsed, 3, version)
                                guard sqlite3_step(markParsed) == SQLITE_DONE else {
                                    throw UsageDatabaseError.sqlite("Parser version update failed")
                                }
                            }
                            if existingID != nil {
                                sqlite3_reset(fixRange)
                                sqlite3_bind_int64(fixRange, 1, fileID)
                                guard sqlite3_step(fixRange) == SQLITE_DONE else {
                                    throw UsageDatabaseError.sqlite("File range update failed")
                                }
                            }
                        }
                    }

                    try exec(db, "COMMIT")
                } catch {
                    _ = try? exec(db, "ROLLBACK")
                    throw error
                }
            }

            if !pruneKeys.isEmpty {
                try commitBatch(prune: pruneKeys, upserts: [])
            }

            // Parse & commit in resumable chunks of 200 files.
            var startIdx = 0
            while startIdx < dirtyItems.count {
                let endIdx = min(startIdx + commitBatchSize, dirtyItems.count)
                let chunk = Array(dirtyItems[startIdx..<endIdx])
                startIdx = endIdx

                let outcomes: [ParseFileOutcome]
                if chunk.count > 8 {
                    let resultsBox = OSAllocatedUnfairLock<[ParseFileOutcome?]>(
                        initialState: Array(repeating: nil, count: chunk.count)
                    )
                    let maxWorkers = min(8, max(2, ProcessInfo.processInfo.activeProcessorCount))
                    let sema = DispatchSemaphore(value: maxWorkers)
                    let group = DispatchGroup()
                    let queue = DispatchQueue(label: "ai-usage.scan.\(tool)", qos: .utility, attributes: .concurrent)

                    for idx in chunk.indices {
                        let item = chunk[idx]
                        sema.wait()
                        group.enter()
                        queue.async {
                            let outcome = parseDirtyFile(item, parser: parser)
                            resultsBox.withLock { $0[idx] = outcome }
                            sema.signal()
                            group.leave()
                        }
                    }
                    group.wait()
                    outcomes = resultsBox.withLock { $0.compactMap { $0 } }
                } else {
                    outcomes = chunk.map { parseDirtyFile($0, parser: parser) }
                }

                var toUpsert: [UpsertItem] = []
                for out in outcomes {
                    if out.failed {
                        if out.missingZstd {
                            skippedZst += 1
                        }
                        continue
                    }
                    guard let events = out.events, let fpAfter = out.fpAfter else { continue }
                    let isQuiet = (out.item.fp == fpAfter) && ((now - fpAfter.mtimeSecs) >= activeFileQuietSecs)
                    if isQuiet {
                        toUpsert.append(UpsertItem(skey: out.item.skey, path: out.item.path, fp: fpAfter, events: events))
                    } else {
                        liveKeys.insert(out.item.skey)
                        liveMinTs[out.item.skey] = events.lazy.map(\.replacementStart).min() ?? .infinity
                        for ev in events where ev.ts >= cutoffTs {
                            liveRows.append(CollectedEventRow(
                                sourceKey: out.item.skey, ts: ev.ts, dedupKey: ev.dedupKey, model: ev.model,
                                promptTokens: ev.promptTokens, inp: ev.inp, cr: ev.cr,
                                cw: ev.cw, cw5m: ev.cw5m, cw1h: ev.cw1h, out: ev.out
                            ))
                        }
                    }
                }

                if !toUpsert.isEmpty {
                    try commitBatch(prune: [], upserts: toUpsert)
                }
            }

            if skippedZst > 0 {
                let noun = skippedZst == 1 ? "log" : "logs"
                setScanWarning(tool: tool, message: "\(skippedZst) archived \(noun) skipped (install zstd)")
            }

            let orderClause = (tool == "agy") ? "ORDER BY e.file_id, e.rowid" : ""
            let needsSourceKey = !liveKeys.isEmpty
            let qSQL = needsSourceKey
                ? """
                    SELECT f.source_key, e.ts, e.dedup_key, e.model, e.prompt_tokens,
                           e.inp, e.cr, e.cw, e.cw5m, e.cw1h, e.out
                    FROM events e
                    JOIN files f ON e.file_id = f.id
                    WHERE e.tool = ? AND e.ts >= ?
                    \(orderClause)
                    """
                : """
                    SELECT '', e.ts, e.dedup_key, e.model, e.prompt_tokens,
                           e.inp, e.cr, e.cw, e.cw5m, e.cw1h, e.out
                    FROM events e
                    WHERE e.tool = ? AND e.ts >= ?
                    \(orderClause)
                    """
            let qStmt = try prepare(db, qSQL)
            defer { sqlite3_finalize(qStmt) }
            bindText(qStmt, 1, tool)
            sqlite3_bind_double(qStmt, 2, cutoffTs)

            var modelIntern: [String: String] = [:]
            while sqlite3_step(qStmt) == SQLITE_ROW {
                let skey = needsSourceKey ? columnString(qStmt, 0) : ""
                if needsSourceKey && liveKeys.contains(skey) {
                    // A live file's current events come from its fresh parse; stored events older than
                    // its earliest one are history the file no longer holds, so they still count.
                    guard let liveMin = liveMinTs[skey], sqlite3_column_double(qStmt, 1) < liveMin else { continue }
                }
                let rawModel = columnString(qStmt, 3)
                let internedModel: String
                if let cached = modelIntern[rawModel] {
                    internedModel = cached
                } else {
                    modelIntern[rawModel] = rawModel
                    internedModel = rawModel
                }
                let dedup = (tool == "codex") ? "" : columnString(qStmt, 2)
                onRow(CollectedEventRow(
                    sourceKey: skey,
                    ts: sqlite3_column_double(qStmt, 1),
                    dedupKey: dedup,
                    model: internedModel,
                    promptTokens: Int(sqlite3_column_int64(qStmt, 4)),
                    inp: Int(sqlite3_column_int64(qStmt, 5)),
                    cr: Int(sqlite3_column_int64(qStmt, 6)),
                    cw: Int(sqlite3_column_int64(qStmt, 7)),
                    cw5m: Int(sqlite3_column_int64(qStmt, 8)),
                    cw1h: Int(sqlite3_column_int64(qStmt, 9)),
                    out: Int(sqlite3_column_int64(qStmt, 10))
                ))
            }
            for row in liveRows {
                onRow(row)
            }
        } catch {
            streamToolEventsUncached(tool: tool, paths: paths, cutoffTs: cutoffTs, parser: parser, onRow: onRow)
        }
    }
}

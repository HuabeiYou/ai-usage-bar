import Darwin
import Foundation
import os

// MARK: - Streaming Line Reader (Plain & Zstd)

private func containsBytes(_ haystack: UnsafeBufferPointer<UInt8>, _ needle: [UInt8]) -> Bool {
    let hCount = haystack.count
    let nCount = needle.count
    guard nCount > 0, hCount >= nCount else { return false }
    let first = needle[0]
    let limit = hCount - nCount
    var i = 0
    while i <= limit {
        if haystack[i] == first {
            var match = true
            var j = 1
            while j < nCount {
                if haystack[i + j] != needle[j] {
                    match = false
                    break
                }
                j += 1
            }
            if match { return true }
        }
        i += 1
    }
    return false
}

private func streamLines(fromFd fd: Int32, onLine: (UnsafeBufferPointer<UInt8>) -> Void) throws {
    let chunkSize = 65536
    var readBuf = [UInt8](repeating: 0, count: chunkSize)
    var pending: [UInt8] = []
    pending.reserveCapacity(16384)

    while true {
        let n = Darwin.read(fd, &readBuf, chunkSize)
        if n < 0 {
            if errno == EINTR { continue }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        if n == 0 { break }

        var lineStart = 0
        for i in 0..<n {
            if readBuf[i] == 0x0A { // '\n'
                if pending.isEmpty {
                    let count = i - lineStart
                    if count > 0 {
                        readBuf.withUnsafeBufferPointer { buf in
                            let slice = UnsafeBufferPointer(start: buf.baseAddress!.advanced(by: lineStart), count: count)
                            onLine(slice)
                        }
                    }
                } else {
                    if i > lineStart {
                        pending.append(contentsOf: readBuf[lineStart..<i])
                    }
                    pending.withUnsafeBufferPointer { onLine($0) }
                    if pending.capacity > 262_144 {
                        pending = []
                        pending.reserveCapacity(16384)
                    } else {
                        pending.removeAll(keepingCapacity: true)
                    }
                }
                lineStart = i + 1
            }
        }
        if lineStart < n {
            pending.append(contentsOf: readBuf[lineStart..<n])
        }
    }

    if !pending.isEmpty {
        pending.withUnsafeBufferPointer { onLine($0) }
    }
}

private let zstdStallTimeoutSecs: TimeInterval = 30

private func streamJSONLLines(
    path: String,
    disableZstd: Bool = false,
    onLine: (UnsafeBufferPointer<UInt8>) -> Void
) throws {
    if !path.hasSuffix(".zst") {
        // O_NONBLOCK so a FIFO named *.jsonl cannot hang open(); only regular files are read.
        let fd = open(path, O_RDONLY | O_NONBLOCK)
        guard fd >= 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(EINVAL))
        }
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) & ~O_NONBLOCK)
        try streamLines(fromFd: fd, onLine: onLine)
        return
    }

    if disableZstd {
        throw MissingZstdError()
    }
    guard let zstdPath = RuntimeEnvironment.findZstdBinary() else {
        throw MissingZstdError()
    }
    // zstd blocks opening a FIFO; only hand it regular files.
    var zst = stat()
    guard stat(path, &zst) == 0, (zst.st_mode & S_IFMT) == S_IFREG else {
        throw NSError(domain: NSPOSIXErrorDomain, code: Int(EINVAL))
    }

    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: zstdPath)
    proc.arguments = ["-dc", "--quiet", path]
    let outPipe = Pipe()
    proc.standardInput = FileHandle.nullDevice
    proc.standardOutput = outPipe
    proc.standardError = FileHandle.nullDevice
    do {
        try proc.run()
    } catch {
        throw MissingZstdError()
    }
    // Close write end in parent so EOF propagates cleanly.
    try? outPipe.fileHandleForWriting.close()
    let readFd = outPipe.fileHandleForReading.fileDescriptor
    var streamSucceeded = false
    defer {
        try? outPipe.fileHandleForReading.close()
        if !streamSucceeded && proc.isRunning {
            proc.terminate()
            let deadline = Date().addingTimeInterval(1.0)
            while proc.isRunning && Date() < deadline {
                usleep(20_000)
            }
            if proc.isRunning {
                kill(proc.processIdentifier, SIGKILL)
            }
        }
        proc.waitUntilExit()
    }
    // Watchdog: if zstd produces no complete line for zstdStallTimeoutSecs, kill it so a hung
    // decompressor cannot hold the scan lock (and block every later refresh) forever.
    // Uptime pauses while the Mac sleeps (as does the timer below), so waking mid-decompression
    // is not mistaken for a stall.
    let lastProgress = OSAllocatedUnfairLock(initialState: ProcessInfo.processInfo.systemUptime)
    let zstdPid = proc.processIdentifier
    let watchdog = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
    watchdog.schedule(deadline: .now() + 5, repeating: 5)
    watchdog.setEventHandler {
        if ProcessInfo.processInfo.systemUptime - lastProgress.withLock({ $0 }) > zstdStallTimeoutSecs {
            kill(zstdPid, SIGKILL)
        }
    }
    watchdog.resume()
    defer { watchdog.cancel() }

    try streamLines(fromFd: readFd) { line in
        lastProgress.withLock { $0 = ProcessInfo.processInfo.systemUptime }
        onLine(line)
    }
    watchdog.cancel()
    streamSucceeded = true
    try? outPipe.fileHandleForReading.close()
    proc.waitUntilExit()
    guard proc.terminationReason == .exit && proc.terminationStatus == 0 else {
        throw NSError(
            domain: "AIUsage.Zstd",
            code: Int(proc.terminationStatus),
            userInfo: [NSLocalizedDescriptionKey: "zstd exited with status \(proc.terminationStatus)"]
        )
    }
}

private func parseJSONObject(_ bytes: UnsafeBufferPointer<UInt8>) -> [String: Any]? {
    guard let base = bytes.baseAddress, bytes.count > 1 else { return nil }
    let data = Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: base), count: bytes.count, deallocator: .none)
    return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
}

// MARK: - Log File Discovery

private func findFilesRecursively(under root: String, extensions: [String]) -> [String] {
    let fm = FileManager.default
    var isDir: ObjCBool = false
    guard fm.fileExists(atPath: root, isDirectory: &isDir), isDir.boolValue else { return [] }
    guard let enumerator = fm.enumerator(
        at: URL(fileURLWithPath: root),
        includingPropertiesForKeys: [.isRegularFileKey],
        options: [.skipsPackageDescendants]
    ) else {
        return []
    }
    var out: [String] = []
    for case let url as URL in enumerator {
        let path = url.path
        for ext in extensions {
            if path.hasSuffix(ext) {
                out.append(path)
                break
            }
        }
    }
    return out
}

private func findAgyTranscriptFiles(config: BackendConfig) -> [String] {
    let fm = FileManager.default
    var out: [String] = []

    func collectBrainTranscripts(brainDir: String) {
        guard let entries = try? fm.contentsOfDirectory(atPath: brainDir) else { return }
        for entry in entries {
            let candidate = "\(brainDir)/\(entry)/.system_generated/logs/transcript.jsonl"
            if fm.fileExists(atPath: candidate) {
                out.append(candidate)
            }
        }
    }

    if let overrides = config.agyTranscriptRootsOverride {
        for root in overrides {
            collectBrainTranscripts(brainDir: root)
        }
        return out
    }

    let home = config.homeDir
    collectBrainTranscripts(brainDir: home + "/.gemini/antigravity-cli/brain")
    collectBrainTranscripts(brainDir: home + "/.gemini/antigravity/brain")
    collectBrainTranscripts(brainDir: home + "/.gemini/antigravity-acp/brain")

    let t3AgyBase = home + "/.t3/userdata/providers/antigravity"
    if let accounts = try? fm.contentsOfDirectory(atPath: t3AgyBase) {
        for acc in accounts {
            collectBrainTranscripts(brainDir: "\(t3AgyBase)/\(acc)/antigravity-acp/brain")
        }
    }
    return out
}

// MARK: - Per-Tool Parsers

enum LogScanner {
    private static let usageNeedle = Array("\"usage\"".utf8)
    private static let turnContextNeedle = Array("turn_context".utf8)
    private static let tokenCountNeedle = Array("token_count".utf8)
    private static let inputTokensNeedle = Array("input_tokens".utf8)
    private static let outputTokensNeedle = Array("output_tokens".utf8)

    static func parseClaudeFile(_ path: String) throws -> [RawParsedEvent] {
        struct SeenClaude {
            let ts: Double
            let dedupKey: String
            let model: String
            let outTok: Int
            let inp: Int
            let cr: Int
            let cw5m: Int
            let cw1h: Int
        }

        var seen: [String: SeenClaude] = [:]
        var order: [String] = []

        try streamJSONLLines(path: path) { line in
            guard containsBytes(line, usageNeedle) else { return }
            autoreleasepool {
                guard let entry = parseJSONObject(line),
                      let msg = entry["message"] as? [String: Any],
                      let usage = msg["usage"] as? [String: Any],
                      let model = msg["model"] as? String, !model.isEmpty,
                      let tsRaw = entry["timestamp"] as? String,
                      let tsVal = parseISOUTCTimestamp(tsRaw) else {
                    return
                }

                let outTok = nonnegInt(usage["output_tokens"])
                let rawReqId = (entry["requestId"] as? String).flatMap({ $0.isEmpty ? nil : $0 })
                    ?? (msg["id"] as? String).flatMap({ $0.isEmpty ? nil : $0 })

                let dedupKey: String
                let localKey: String
                if let reqId = rawReqId {
                    dedupKey = reqId
                    localKey = "id\0\(reqId)"
                } else {
                    dedupKey = ""
                    localKey = "anon\0\(tsRaw)\0\(outTok)"
                }

                if let prev = seen[localKey], outTok < prev.outTok {
                    return
                }
                if seen[localKey] == nil {
                    order.append(localKey)
                }

                let inp = nonnegInt(usage["input_tokens"])
                let cr = nonnegInt(usage["cache_read_input_tokens"])
                let cc = usage["cache_creation"] as? [String: Any]
                var cw5m = nonnegInt(cc?["ephemeral_5m_input_tokens"])
                let cw1h = nonnegInt(cc?["ephemeral_1h_input_tokens"])
                let cwTotal = nonnegInt(usage["cache_creation_input_tokens"])
                if cw5m + cw1h == 0 && cwTotal > 0 {
                    cw5m = cwTotal
                }
                seen[localKey] = SeenClaude(
                    ts: tsVal, dedupKey: dedupKey, model: model,
                    outTok: outTok, inp: inp, cr: cr, cw5m: cw5m, cw1h: cw1h
                )
            }
        }

        var events: [RawParsedEvent] = []
        events.reserveCapacity(order.count)
        for key in order {
            guard let item = seen[key] else { continue }
            let promptTokens = item.inp + item.cw5m + item.cw1h + item.cr
            events.append(RawParsedEvent(
                ts: item.ts, dedupKey: item.dedupKey, model: item.model,
                promptTokens: promptTokens, inp: item.inp, cr: item.cr,
                cw: 0, cw5m: item.cw5m, cw1h: item.cw1h, out: item.outTok
            ))
        }
        return events
    }

    static func parseCodexFile(_ path: String, disableZstd: Bool = false) throws -> [RawParsedEvent] {
        struct CodexTotals {
            let total: Int
            let inp: Int
            let cr: Int
            let cw: Int
            let out: Int
        }

        var model: String? = nil
        var prevTot: CodexTotals? = nil
        var events: [RawParsedEvent] = []

        try streamJSONLLines(path: path, disableZstd: disableZstd) { line in
            guard containsBytes(line, turnContextNeedle) || containsBytes(line, tokenCountNeedle) else { return }
            autoreleasepool {
                guard let entry = parseJSONObject(line),
                      let etype = entry["type"] as? String,
                      let payload = entry["payload"] as? [String: Any] else {
                    return
                }

                if etype == "turn_context" {
                    if let m = payload["model"] as? String, !m.isEmpty {
                        model = m
                    }
                    return
                }
                guard etype == "event_msg", (payload["type"] as? String) == "token_count",
                      let info = payload["info"] as? [String: Any] else {
                    return
                }

                let totDict: [String: Any]
                if let rawTot = info["total_token_usage"], !(rawTot is NSNull) {
                    guard let d = rawTot as? [String: Any] else { return }
                    totDict = d
                } else {
                    totDict = [:]
                }
                let lastDict = (info["last_token_usage"] as? [String: Any]) ?? [:]

                let currTot = CodexTotals(
                    total: nonnegInt(totDict["total_tokens"]),
                    inp: nonnegInt(totDict["input_tokens"]),
                    cr: nonnegInt(totDict["cached_input_tokens"]),
                    cw: nonnegInt(totDict["cache_write_input_tokens"]),
                    out: nonnegInt(totDict["output_tokens"])
                )

                if let prev = prevTot, currTot.total <= prev.total {
                    return
                }

                let lastIn = nonnegInt(lastDict["input_tokens"])
                let dIn: Int
                let dCr: Int
                let dCw: Int
                let dOut: Int
                if let prev = prevTot {
                    dIn = max(0, currTot.inp - prev.inp)
                    dCr = max(0, currTot.cr - prev.cr)
                    dCw = max(0, currTot.cw - prev.cw)
                    dOut = max(0, currTot.out - prev.out)
                } else {
                    // First event uses last_token_usage so forked sessions don't recount parent totals.
                    dIn = lastIn
                    dCr = nonnegInt(lastDict["cached_input_tokens"])
                    dCw = nonnegInt(lastDict["cache_write_input_tokens"])
                    dOut = nonnegInt(lastDict["output_tokens"])
                }
                prevTot = currTot

                guard let tsRaw = entry["timestamp"] as? String,
                      let tsVal = parseISOUTCTimestamp(tsRaw),
                      let activeModel = model, !activeModel.isEmpty else {
                    return
                }

                let uncachedIn = max(0, dIn - dCr - dCw)
                let promptTokens = lastIn > 0 ? lastIn : dIn
                events.append(RawParsedEvent(
                    ts: tsVal, dedupKey: "", model: activeModel,
                    promptTokens: promptTokens, inp: uncachedIn, cr: dCr,
                    cw: dCw, cw5m: 0, cw1h: 0, out: dOut
                ))
            }
        }
        return events
    }

    private static func stringifyStepIndex(_ value: Any?) -> String {
        guard let value, !(value is NSNull) else { return "None" }
        if let s = value as? String { return s }
        if let b = jsonBool(value) { return b ? "True" : "False" }
        if let i = jsonStrictInt(value) { return String(i) }
        if let d = jsonDouble(value) { return String(d) }
        return String(describing: value)
    }

    static func parseAgyFile(_ path: String) throws -> [RawParsedEvent] {
        let parts = path.split(separator: "/").map(String.init)
        let convId: String
        if let brainIdx = parts.firstIndex(of: "brain"), brainIdx + 1 < parts.count {
            convId = parts[brainIdx + 1]
        } else {
            convId = path
        }

        var seen = Set<String>()
        var events: [RawParsedEvent] = []

        try streamJSONLLines(path: path) { line in
            guard containsBytes(line, inputTokensNeedle) || containsBytes(line, outputTokensNeedle) else { return }
            autoreleasepool {
                guard let entry = parseJSONObject(line) else { return }
                guard entry["input_tokens"] != nil || entry["output_tokens"] != nil else { return }
                guard let tsRaw = entry["created_at"] as? String,
                      let tsVal = parseISOUTCTimestamp(tsRaw),
                      let rawModel = entry["model"] as? String, !rawModel.isEmpty else {
                    return
                }

                let stepStr = stringifyStepIndex(entry["step_index"])
                let dedupKey = "\(convId)\0\(stepStr)"
                guard seen.insert(dedupKey).inserted else { return }

                let inp = nonnegInt(entry["input_tokens"])
                let cr = nonnegInt(entry["cache_read_tokens"])
                let out = nonnegInt(entry["output_tokens"])
                events.append(RawParsedEvent(
                    ts: tsVal, dedupKey: dedupKey, model: rawModel,
                    promptTokens: inp + cr, inp: inp, cr: cr,
                    cw: 0, cw5m: 0, cw1h: 0, out: out
                ))
            }
        }
        return events
    }

    // MARK: - Tool Event Scanners (Streaming, Low-Memory)

    @discardableResult
    static func streamDedupedToolEvents(
        tool: UsageTool,
        cutoffTs: Double,
        useCache: Bool = true,
        retentionDays: Int? = nil,
        config: BackendConfig = .standard,
        onEvent: (UsageEventRecord) -> Void
    ) -> Bool {
        let fm = FileManager.default
        let dbExists = fm.fileExists(atPath: config.scanDBPath)

        switch tool {
        case .codex:
            let codexHome = RuntimeEnvironment.codexHomeDir(config: config)
            let roots = [codexHome + "/sessions", codexHome + "/archived_sessions"]
            var paths: [String] = []
            for root in roots {
                paths.append(contentsOf: findFilesRecursively(under: root, extensions: [".jsonl", ".jsonl.zst"]))
            }
            if paths.isEmpty && !dbExists { return false }
            let disableZstd = config.disableZstd
            UsageDatabase.streamToolEvents(
                tool: "codex",
                paths: paths,
                cutoffTs: cutoffTs,
                useCache: useCache,
                retentionDays: retentionDays,
                config: config,
                parser: { try parseCodexFile($0, disableZstd: disableZstd) }
            ) { r in
                onEvent(UsageEventRecord(
                    ts: r.ts, model: r.model, promptTokens: r.promptTokens,
                    inp: r.inp, cr: r.cr, cw: r.cw, cw5m: r.cw5m, cw1h: r.cw1h, out: r.out
                ))
            }
            return true

        case .claude:
            let root = RuntimeEnvironment.claudeProjectsDir(config: config)
            let paths = findFilesRecursively(under: root, extensions: [".jsonl"])
            if paths.isEmpty && !dbExists { return false }
            var deduped: [String: UsageEventRecord] = [:]
            UsageDatabase.streamToolEvents(
                tool: "claude",
                paths: paths,
                cutoffTs: cutoffTs,
                useCache: useCache,
                retentionDays: retentionDays,
                config: config,
                parser: parseClaudeFile
            ) { r in
                let rec = UsageEventRecord(
                    ts: r.ts, model: r.model, promptTokens: r.promptTokens,
                    inp: r.inp, cr: r.cr, cw: r.cw, cw5m: r.cw5m, cw1h: r.cw1h, out: r.out
                )
                if !r.dedupKey.isEmpty {
                    if let prev = deduped[r.dedupKey] {
                        if rec.out >= prev.out {
                            deduped[r.dedupKey] = rec
                        }
                    } else {
                        deduped[r.dedupKey] = rec
                    }
                } else {
                    onEvent(rec)
                }
            }
            for rec in deduped.values {
                onEvent(rec)
            }
            return true

        case .agy:
            let paths = findAgyTranscriptFiles(config: config)
            if paths.isEmpty && !dbExists { return false }
            var seen = Set<String>()
            UsageDatabase.streamToolEvents(
                tool: "agy",
                paths: paths,
                cutoffTs: cutoffTs,
                useCache: useCache,
                retentionDays: retentionDays,
                config: config,
                parser: parseAgyFile
            ) { r in
                if !r.dedupKey.isEmpty {
                    guard seen.insert(r.dedupKey).inserted else { return }
                }
                onEvent(UsageEventRecord(
                    ts: r.ts, model: r.model, promptTokens: r.promptTokens,
                    inp: r.inp, cr: r.cr, cw: r.cw, cw5m: r.cw5m, cw1h: r.cw1h, out: r.out
                ))
            }
            return true
        }
    }

    static func scanClaudeEvents(
        cutoffTs: Double,
        useCache: Bool = true,
        retentionDays: Int? = nil,
        config: BackendConfig = .standard
    ) -> [UsageEventRecord]? {
        var events: [UsageEventRecord] = []
        let ok = streamDedupedToolEvents(tool: .claude, cutoffTs: cutoffTs, useCache: useCache, retentionDays: retentionDays, config: config) {
            events.append($0)
        }
        return ok ? events : nil
    }

    static func scanCodexEvents(
        cutoffTs: Double,
        useCache: Bool = true,
        retentionDays: Int? = nil,
        config: BackendConfig = .standard
    ) -> [UsageEventRecord]? {
        var events: [UsageEventRecord] = []
        let ok = streamDedupedToolEvents(tool: .codex, cutoffTs: cutoffTs, useCache: useCache, retentionDays: retentionDays, config: config) {
            events.append($0)
        }
        return ok ? events : nil
    }

    static func scanAgyEvents(
        cutoffTs: Double,
        useCache: Bool = true,
        retentionDays: Int? = nil,
        config: BackendConfig = .standard
    ) -> [UsageEventRecord]? {
        var events: [UsageEventRecord] = []
        let ok = streamDedupedToolEvents(tool: .agy, cutoffTs: cutoffTs, useCache: useCache, retentionDays: retentionDays, config: config) {
            events.append($0)
        }
        return ok ? events : nil
    }

    static func toolIsInstalled(_ tool: UsageTool, config: BackendConfig = .standard) -> Bool {
        if RuntimeEnvironment.findExecutable(tool.rawValue) != nil {
            return true
        }
        let fm = FileManager.default
        var isDir: ObjCBool = false
        switch tool {
        case .codex:
            let home = RuntimeEnvironment.codexHomeDir(config: config)
            return (fm.fileExists(atPath: home + "/sessions", isDirectory: &isDir) && isDir.boolValue)
                || (fm.fileExists(atPath: home + "/archived_sessions", isDirectory: &isDir) && isDir.boolValue)
        case .claude:
            let dir = RuntimeEnvironment.claudeProjectsDir(config: config)
            return fm.fileExists(atPath: dir, isDirectory: &isDir) && isDir.boolValue
        case .agy:
            return !findAgyTranscriptFiles(config: config).isEmpty
        }
    }

    // MARK: - Analytics Report Builder

    static func buildAnalyticsReport(
        days: Int,
        useCache: Bool = true,
        now: Date = Date(),
        config: BackendConfig = .standard
    ) -> AnalyticsReport {
        let (startDt, dates, bounds) = PricingCatalog.dayBounds(days: days, now: now)
        let cutoffTs = startDt.timeIntervalSince1970

        let userCfg = PricingCatalog.loadUserPrices(config: config)
        let cache = PricingCatalog.loadCatalogCache(config: config)
        let catalog = PricingCatalog.buildEffectiveCatalog(cache: cache, userCfg: userCfg)
        let retentionDays = userCfg.historyRetentionDays

        let startBound = bounds[0]
        let endTs = min(now.timeIntervalSince1970, bounds[days])

        struct ModelAcc {
            var usd: Double = 0.0
            var reqs: Int = 0
            var inTok: Int = 0
            var crTok: Int = 0
        }
        struct UnpricedAcc {
            var reqs: Int = 0
            var tokens: Int = 0
        }

        // Stream & aggregate each tool sequentially under the scan lock so we never hold
        // 486k event structs in RAM across all 3 tools at once.
        var toolsOut: [AnalyticsToolReport] = []
        var anyLowerBound = false
        var scannedEarliest: [UsageTool: Double] = [:]

        for tool in UsageTool.allCases {
            let installed = toolIsInstalled(tool, config: config)
            let isAnth = (tool == .claude)

            var dailyUsd = Array(repeating: 0.0, count: days)
            var dailyReqs = Array(repeating: 0, count: days)
            var dailyIn = Array(repeating: 0, count: days)
            var dailyCr = Array(repeating: 0, count: days)
            var dailyUnpriced = Array(repeating: 0, count: days)

            var perModel: [String: ModelAcc] = [:]
            var unpriced: [String: UnpricedAcc] = [:]
            var totalUsd = 0.0
            var totalReqs = 0
            var totalIn = 0
            var totalCr = 0
            var resolveCache: [String: PricingCatalog.ResolvedModel] = [:]
            var localEarliest: Double? = nil

            streamDedupedToolEvents(
                tool: tool,
                cutoffTs: cutoffTs,
                useCache: useCache,
                retentionDays: retentionDays,
                config: config
            ) { ev in
                if localEarliest == nil || ev.ts < localEarliest! {
                    localEarliest = ev.ts
                }
                if ev.ts < startBound || ev.ts > endTs { return }
                let resolved: PricingCatalog.ResolvedModel
                if let cached = resolveCache[ev.model] {
                    resolved = cached
                } else {
                    let r = PricingCatalog.resolveModel(ev.model, catalog: catalog, userCfg: userCfg)
                    resolveCache[ev.model] = r
                    resolved = r
                }
                if resolved.status == .ignored { return }
                guard let dIdx = PricingCatalog.dayIndex(for: ev.ts, bounds: bounds, days: days) else { return }

                let pTok = max(0, ev.promptTokens)
                let nInp = max(0, ev.inp)
                let nCr = max(0, ev.cr)
                let nCw = max(0, ev.cw)
                let nCw5m = max(0, ev.cw5m)
                let nCw1h = max(0, ev.cw1h)
                let nOut = max(0, ev.out)
                let recIn = nInp + nCr + nCw + nCw5m + nCw1h

                totalReqs += 1
                totalIn += recIn
                totalCr += nCr
                dailyReqs[dIdx] += 1
                dailyIn[dIdx] += recIn
                dailyCr[dIdx] += nCr

                guard let key = resolved.key else { return }
                if resolved.status == .unpriced {
                    var u = unpriced[key] ?? UnpricedAcc()
                    u.reqs += 1
                    u.tokens += pTok + nOut
                    unpriced[key] = u
                    dailyUnpriced[dIdx] += 1
                    return
                }
                guard let entry = resolved.entry else { return }
                let entryIsAnth = isAnth || entry.provider == "anthropic"
                let rates = PricingCatalog.effectiveRatesForRequest(entry: entry, promptTokens: pTok, isAnthropic: entryIsAnth)
                let usd = (
                    Double(nInp) * rates.rIn
                    + Double(nCr) * rates.rCr
                    + Double(nCw) * rates.rCw
                    + Double(nCw5m) * rates.rCw5m
                    + Double(nCw1h) * rates.rCw1h
                    + Double(nOut) * rates.rOut
                ) / 1_000_000.0

                totalUsd += usd
                dailyUsd[dIdx] += usd
                var acc = perModel[key] ?? ModelAcc()
                acc.usd += usd
                acc.reqs += 1
                acc.inTok += recIn
                acc.crTok += nCr
                perModel[key] = acc
            }

            if let localEarliest {
                scannedEarliest[tool] = localEarliest
            }
            let scanErr = UsageDatabase.scanWarning(tool: tool.rawValue)

            var modelsList: [ModelCost] = []
            for (model, stats) in perModel.sorted(by: { $0.value.usd > $1.value.usd }) {
                if stats.usd <= 0 && !(catalog[model]?.free ?? false) { continue }
                let hitPct = stats.inTok > 0
                    ? roundHalfToEven(100.0 * Double(stats.crTok) / Double(stats.inTok), places: 1)
                    : nil
                modelsList.append(ModelCost(
                    model: model,
                    usd: roundHalfToEven(stats.usd, places: 2),
                    requests: stats.reqs,
                    cacheHitPct: hitPct
                ))
            }

            let unpricedList = unpriced
                .sorted { ($0.value.reqs != $1.value.reqs) ? ($0.value.reqs > $1.value.reqs) : ($0.key < $1.key) }
                .map { UnpricedModel(model: $0.key, requests: $0.value.reqs, tokens: $0.value.tokens, status: "unknown") }

            let toolLower = !unpricedList.isEmpty || (scanErr != nil)
            if toolLower { anyLowerBound = true }

            let toolHit = totalIn > 0
                ? roundHalfToEven(100.0 * Double(totalCr) / Double(totalIn), places: 1)
                : nil

            toolsOut.append(AnalyticsToolReport(
                tool: tool,
                installed: installed,
                hasUsage: totalReqs > 0,
                earliestDate: nil,
                error: scanErr,
                usd: roundHalfToEven(totalUsd, places: 2),
                requests: totalReqs,
                inputTokens: totalIn,
                cacheReadTokens: totalCr,
                cacheHitPct: toolHit,
                lowerBound: toolLower,
                daily: DailySeries(
                    usd: dailyUsd.map { roundHalfToEven($0, places: 2) },
                    requests: dailyReqs,
                    inputTokens: dailyIn,
                    cacheReadTokens: dailyCr,
                    unpricedRequests: dailyUnpriced
                ),
                models: modelsList,
                unpriced: unpricedList
            ))
        }

        let earliestByTool = useCache ? UsageDatabase.earliestIndexedTsByTool(config: config) : [:]
        toolsOut = toolsOut.map { tr in
            var earliestTs = earliestByTool[tr.tool.rawValue]
            if let localTs = scannedEarliest[tr.tool], earliestTs == nil || localTs < earliestTs! {
                earliestTs = localTs
            }
            let earliestDate = earliestTs.map { formatLocalYMD(Date(timeIntervalSince1970: $0)) }
            return AnalyticsToolReport(
                tool: tr.tool,
                installed: tr.installed,
                hasUsage: tr.hasUsage,
                earliestDate: earliestDate,
                error: tr.error,
                usd: tr.usd,
                requests: tr.requests,
                inputTokens: tr.inputTokens,
                cacheReadTokens: tr.cacheReadTokens,
                cacheHitPct: tr.cacheHitPct,
                lowerBound: tr.lowerBound,
                daily: tr.daily,
                models: tr.models,
                unpriced: tr.unpriced
            )
        }

        return AnalyticsReport(
            schema: 1,
            generatedAt: now,
            days: days,
            start: startDt,
            end: now,
            dates: dates,
            lowerBound: anyLowerBound,
            tools: toolsOut,
            pricing: PricingCatalog.pricingMetadata(cache: cache, userCfg: userCfg, config: config)
        )
    }
}

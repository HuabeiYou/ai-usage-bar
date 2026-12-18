import Foundation
import SQLite3

private func check(_ condition: Bool, _ message: String, line: Int = #line) {
    guard condition else {
        print("FAIL at line \(line): \(message)")
        exit(1)
    }
}

private func fixture(_ path: String, _ lines: [String]) throws {
    try FileManager.default.createDirectory(
        at: URL(fileURLWithPath: path).deletingLastPathComponent(), withIntermediateDirectories: true
    )
    try lines.joined(separator: "\n").write(toFile: path, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -60)], ofItemAtPath: path)
}

private let first = "2026-01-10T07:59:45Z"
private let next = "2026-01-10T08:00:10Z"
private let context = #"{"type":"turn_context","payload":{"model":"gpt-6.3-astra"}}"#
private let ordinary = #"{"input_tokens":100,"cached_input_tokens":80,"cache_write_input_tokens":5,"output_tokens":30,"reasoning_output_tokens":20,"total_tokens":130}"#
private let twice = #"{"input_tokens":200,"cached_input_tokens":160,"cache_write_input_tokens":10,"output_tokens":60,"total_tokens":260}"#
private let compact = #"{"input_tokens":120,"cached_input_tokens":110,"output_tokens":20,"total_tokens":140}"#
private let zero = #"{"input_tokens":0,"output_tokens":0,"total_tokens":30}"#

private func response(_ id: String, _ usage: String, extra: String = "", at ts: String = next) -> String {
    #"{"type":"token_usage_record","timestamp":"\#(ts)","payload":{"response_id":"\#(id)","usage":\#(usage)\#(extra)}}"#
}

private func snapshot(_ total: String, _ last: String, at ts: String = next) -> String {
    #"{"type":"event_msg","timestamp":"\#(ts)","payload":{"type":"token_count","info":{"total_token_usage":\#(total),"last_token_usage":\#(last)}}}"#
}

private let paired = [
    context, response("r1", ordinary, at: first), snapshot(ordinary, ordinary),
    response("compact", compact), #"{"type":"compacted","payload":{}}"#, snapshot(ordinary, zero)
]

private func testCodex(_ dir: String) throws {
    let path = dir + "/parser.jsonl"
    try fixture(path, paired + [
        response("compact", compact), // replay
        response("r2", ordinary, extra: #","model":"gpt-6.1-sol""#), // no final snapshot
        response("r3", ordinary) // two distinct responses may have identical usage
    ])
    let events = try LogScanner.parseCodexFile(path).events
    check(events.map(\.promptTokens) == [100, 120, 100, 100], "one row per response, including compaction and EOF")
    check(events[0].ts == parseISOUTCTimestamp(next), "keep the original day for an existing mirrored event")
    check(events[0].inp == 15 && events[0].cr == 80 && events[0].cw == 5 && events[0].out == 30,
          "cached input and reasoning are already included in Codex totals")
    check(events[2].model == "gpt-6.1-sol" && events[3].model == "gpt-6.3-astra", "model fallback is per response")

    let inherited = #"{"input_tokens":500,"cached_input_tokens":380,"output_tokens":50,"total_tokens":550}"#
    let advanced = #"{"input_tokens":530,"cached_input_tokens":395,"output_tokens":53,"total_tokens":583}"#
    try fixture(path, [context, snapshot(inherited, ordinary), snapshot(inherited, ordinary),
                       snapshot(advanced, #"{"input_tokens":30,"output_tokens":3}"#)])
    let legacy = try LogScanner.parseCodexFile(path).events
    check(legacy.map(\.inp) == [15, 15] && legacy.map(\.out) == [30, 3], "legacy fork baseline and repeated counter")

    try fixture(path, [context, snapshot(ordinary, ordinary), response("r2", ordinary, at: first),
                       snapshot(ordinary, ordinary), snapshot(twice, ordinary)])
    let repeated = try LogScanner.parseCodexFile(path).events
    check(repeated.count == 2 && repeated.last?.ts == parseISOUTCTimestamp(next),
          "a repeated counter between the response and its mirror must not duplicate usage")

    try fixture(path, [
        #"{"type":"session_meta","payload":{"id":"child"}}"#, context,
        response("parent-id", ordinary, extra: #","thread_id":"parent""#), snapshot(ordinary, ordinary),
        response("invalid", "{}"), snapshot(advanced, compact),
        response("new", ordinary, extra: #","thread_id":"child""#)
    ])
    let mixed = try LogScanner.parseCodexFile(path).events
    check(mixed.count == 2 && mixed.last?.inp == 15, "skip foreign response and mirror, keep legacy fallback")

    try fixture(path, paired + [
        response("bad", "{}"),
        snapshot(#"{"input_tokens":320,"cached_input_tokens":270,"cache_write_input_tokens":10,"output_tokens":80,"total_tokens":400}"#, ordinary)
    ])
    let recovered = try LogScanner.parseCodexFile(path).events
    check(recovered.map(\.promptTokens) == [100, 120, 100] && recovered.map(\.out) == [30, 20, 30],
          "fallback after compaction must not recount the compaction in a cumulative delta")

    try fixture(path, [response("solo", compact, extra: #","model":"gpt-6.1-sol""#)])
    check(try LogScanner.parseCodexFile(path).events.first?.out == 20, "self-contained records need no turn context")
}

private func testReports(_ config: BackendConfig) throws {
    let now = parseISOUTCDate("2026-01-10T20:00:00Z")!
    let cx = config.codexHomeOverride! + "/sessions/test.jsonl"
    let ag = config.agyTranscriptRootsOverride![0] + "/abc/.system_generated/logs/transcript.jsonl"
    let other = config.agyTranscriptRootsOverride![1] + "/abc/.system_generated/logs/transcript.jsonl"
    let cl = config.claudeProjectsOverride! + "/log.jsonl"
    try fixture(cx, paired)
    try fixture(other, [
        #"{"step_index":2,"created_at":"2026-01-10T08:00:10Z","input_tokens":5,"output_tokens":7}"#
    ])
    try fixture(ag, [
        #"{"type":"CHECKPOINT","step_index":1,"created_at":"2026-01-10T07:59:45Z","input_tokens":20,"cache_read_tokens":70,"output_tokens":10}"#,
        #"{"step_index":2,"created_at":"2026-01-10T08:00:10Z","input_tokens":5,"output_tokens":7}"#,
        #"{"step_index":2,"created_at":"2026-01-10T08:00:10Z","model":"gemini-4-neon","input_tokens":5,"output_tokens":7}"#,
        #"{"created_at":"2026-01-10T08:00:11Z","model":" ","cache_read_tokens":30}"#,
        #"{"created_at":"2026-01-10T08:00:12Z","output_tokens":10}"#,
        #"{"step_index":4,"created_at":"2026-01-10T08:00:10Z","input_tokens":0,"output_tokens":0}"#
    ])
    try fixture(cl, [
        #"{"timestamp":"2026-01-10T08:00:10Z","requestId":"r","message":{"model":"claude-opus-5-5","usage":{"output_tokens":5}}}"#,
        #"{"timestamp":"2026-01-10T08:00:11Z","requestId":"r","message":{"model":"claude-opus-5-5","usage":{"input_tokens":3,"cache_read_input_tokens":20,"cache_creation_input_tokens":15,"cache_creation":{"ephemeral_5m_input_tokens":10,"ephemeral_1h_input_tokens":5},"output_tokens":12}}}"#,
        #"{"timestamp":"2026-01-10T08:00:12Z","message":{"model":"<synthetic>","usage":{"input_tokens":99}}}"#,
        #"{"timestamp":"2026-01-10T08:00:13Z","message":{"model":"unlisted","usage":{"input_tokens":3000000000,"output_tokens":7}}}"#
    ])
    let catalog = PricingCatalog.builtinPrices
    for days in [7, 30, 90] {
        let report = LogScanner.buildAnalyticsReport(days: days, now: now, config: config)
        let codex = report[.codex]!
        let claude = report[.claude]!
        let agy = report[.agy]!
        check(codex.tokens == 270 && codex.daily.tokens.last == 270 && codex.inputTokens == 220, "Codex totals and day")
        check(codex.cacheReadTokens == 190 && codex.cacheHitPct == 86.4, "output excluded from cache denominator")
        check(claude.tokens == 3_000_000_057 && claude.models.first?.tokens == 50, "Claude cache writes and streaming dedup")
        check(claude.unpriced.first?.tokens == 3_000_000_007, "named unpriced model included in usage")
        check(agy.tokens == 152 && agy.daily.tokens.suffix(2) == [100, 52], "cache-only and model-less steps across days")
        check(agy.models.first?.tokens == 12 && agy.unpriced.first?.tokens == 140 && agy.lowerBound,
              "prefer a named step, unknown steps contribute tokens only")
        check(agy.unpriced.first?.model == PricingCatalog.unknownAgyModel && agy.usd == 0, "unknown price is never guessed")
        check(!agy.hasPriceWarning && agy.unnamedTokens == 140 && agy.daily.unnamedTokens.suffix(2) == [100, 40],
              "unnamed Antigravity tokens are disclosed without a pricing alert")
        check(agy.daily.missingPriceRequests.allSatisfy { $0 == 0 } && !codex.hasPriceWarning,
              "no daily or tool warning for unnamed steps or priced usage")
        check(claude.hasPriceWarning && claude.daily.missingPriceRequests.last == 1 && claude.unnamedTokens == 0,
              "a named model missing from the catalog still needs a price")
        let neutral = ApiCostSummary(days: days, segments: [], totalUsd: 0, overallCacheHitPct: nil,
                                     unpriced: agy.unpriced.map { (.agy, $0) })
        check(neutral.missingPrices.isEmpty, "no menu bar or usage banner for unnamed steps")
        let mixed = ApiCostSummary(days: days, segments: [], totalUsd: 0, overallCacheHitPct: nil,
                                   unpriced: neutral.unpriced + claude.unpriced.map { (.claude, $0) })
        check(mixed.missingPrices.map { $0.item.model } == ["unlisted"], "only missing prices reach the catalog actions")
        for lang in [ResolvedLanguage.en, .zh] {
            let help = L10n.apiValueHelp("$42", unnamedTokens: agy.unnamedTokens, lang: lang)
            check(help.contains("140") && help.contains("Antigravity") && !help.contains("≥"), "neutral price tooltip")
            check(L10n.apiValueHelp("$42", unnamedTokens: 0, lang: lang) == "$42", "no disclosure for fully priced usage")
        }
        for tool in report.tools {
            check(tool.daily.tokens.count == days && tool.daily.tokens.reduce(0, +) == tool.tokens, "daily totals")
            let modelTotal = tool.models.reduce(0) { $0 + $1.tokens } + tool.unpriced.reduce(0) { $0 + $1.tokens }
            check(modelTotal == tool.tokens, "model totals")
            var rows: [UsageEventRecord] = []
            LogScanner.streamDedupedToolEvents(tool: tool.tool, cutoffTs: report.start.timeIntervalSince1970,
                                              config: config) { rows.append($0) }
            let cost = PricingCatalog.priceUsageRecords(days: days, records: rows, catalog: catalog, userCfg: UserPricingConfig(),
                                                        isAnthropic: tool.tool == .claude, now: now)!
            check(cost.tokens == tool.tokens && cost.models == tool.models && cost.unpricedList == tool.unpriced,
                  "usage and analytics must agree for \(tool.tool)")
        }
        let uncached = LogScanner.buildAnalyticsReport(days: days, useCache: false, now: now, config: config)
        for tool in report.tools {
            check(uncached[tool.tool]?.tokens == tool.tokens, "cached and uncached totals")
        }
        let decoded = try JSONDecoder().decode(AnalyticsReport.self, from: JSONEncoder().encode(report))
        check(decoded.tools == report.tools, "report round trip")
    }
}

private func testPriceWarnings(_ config: BackendConfig) throws {
    let now = parseISOUTCDate("2026-01-10T20:00:00Z")!
    let ag = config.agyTranscriptRootsOverride![0] + "/mixed/.system_generated/logs/transcript.jsonl"
    try fixture(ag, [
        #"{"step_index":1,"created_at":"2026-01-10T08:04:00Z","model":"not-in-catalog","input_tokens":32}"#
    ])
    let zst = config.codexHomeOverride! + "/sessions/disabled.jsonl.zst"
    try fixture(zst, [context])
    let report = LogScanner.buildAnalyticsReport(days: 7, now: now, config: config)
    let mixed = report[.agy]!
    check(mixed.hasPriceWarning && mixed.unnamedTokens == 140 && mixed.tokens == 184,
          "named and unnamed usage can coexist in one tool")
    check(mixed.daily.missingPriceRequests.suffix(2) == [0, 1] && mixed.daily.unnamedTokens.suffix(2) == [100, 40],
          "a missing price only warns on its own day")
    check(report[.codex]!.error != nil && report[.codex]!.hasPriceWarning, "unreadable archive still warns")
}

private func testReindex(_ config: BackendConfig) throws {
    let path = config.codexHomeOverride! + "/sessions/test.jsonl"
    let gone = config.codexHomeOverride! + "/sessions/gone.jsonl"
    try fixture(gone, [context, snapshot(ordinary, ordinary)])
    _ = LogScanner.scanCodexEvents(cutoffTs: 0, config: config)
    try FileManager.default.removeItem(atPath: gone)
    // Simulate the v1.0 index in the disposable test directory. The unchanged
    // source file has a compaction that this old index never saw.
    let db = try UsageDatabase.openDB(config: config)
    let rc = sqlite3_exec(db, """
        DROP TABLE file_parser_versions;
        DELETE FROM events WHERE file_id IN (SELECT id FROM files WHERE source_key='test.jsonl') AND out=20;
        DELETE FROM events WHERE tool='agy' AND model='<unknown-agy-model>';
        """, nil, nil, nil)
    sqlite3_close(db)
    check(rc == SQLITE_OK, "seed legacy index")

    func collect(_ parser: @escaping UsageFileParser) -> [Int] {
        UsageDatabase.collectToolEvents(tool: "codex", paths: [path], cutoffTs: 0, config: config, parser: parser)
            .map { $0.inp + $0.cr + $0.cw + $0.out }.sorted()
    }
    check(collect { _ in throw MissingZstdError() } == [130, 130], "failed scan retains cached history")
    check(collect { try LogScanner.parseCodexFile($0) } == [130, 130, 140], "retry reindexes only the surviving file")
    check(collect { _ in fatalError("unchanged file parsed twice") } == [130, 130, 140], "refresh is idempotent")
    let agy = LogScanner.scanAgyEvents(cutoffTs: 0, config: config) ?? []
    check(agy.reduce(0) { $0 + $1.inp + $1.cr + $1.out } == 152, "unchanged Antigravity logs recover unnamed steps")
}

private func testDelayedMirror(_ config: BackendConfig) throws {
    let path = config.codexHomeOverride! + "/sessions/delayed.jsonl"
    let start = "2030-01-01T07:59:50Z"
    let end = "2030-01-01T08:00:10Z"
    let record = response("delayed", ordinary, at: start)
    func scan() -> [Double] {
        UsageDatabase.collectToolEvents(tool: "codex", paths: [path], cutoffTs: 0,
                                        config: config, parser: { try LogScanner.parseCodexFile($0) })
            .map(\.ts).filter { $0 >= parseISOUTCTimestamp(start)! }
    }
    try fixture(path, [context, record])
    check(scan() == [parseISOUTCTimestamp(start)!], "initial response is available before its snapshot")
    try fixture(path, [context, record, snapshot(ordinary, ordinary, at: end)])
    try FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: path)
    check(scan() == [parseISOUTCTimestamp(end)!], "live late snapshot replaces the original response")
    try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -60)], ofItemAtPath: path)
    check(scan() == [parseISOUTCTimestamp(end)!], "indexed late snapshot replaces the original response")
}

private func testInheritedMirror(_ config: BackendConfig) throws {
    let path = config.codexHomeOverride! + "/sessions/fork.jsonl"
    let older = "2031-01-10T01:00:00Z"
    let inherited = "2031-01-10T01:01:00Z"
    let pruned = "2031-01-10T01:01:30Z"
    let own = "2031-01-10T01:02:00Z"
    func scan() -> [Double] {
        UsageDatabase.collectToolEvents(tool: "codex", paths: [path], cutoffTs: 0,
                                        config: config, parser: { try LogScanner.parseCodexFile($0) })
            .map(\.ts).filter { $0 >= parseISOUTCTimestamp(older)! }.sorted()
    }
    // Only the middle snapshot can still be identified in the current file.
    let triple = #"{"input_tokens":300,"cached_input_tokens":240,"cache_write_input_tokens":15,"output_tokens":90,"total_tokens":390}"#
    try fixture(path, [context, snapshot(ordinary, ordinary, at: older), snapshot(twice, ordinary, at: inherited),
                       snapshot(triple, ordinary, at: pruned)])
    check(scan().count == 3, "seed legacy fork")
    let prefix = [
        #"{"type":"session_meta","payload":{"id":"child"}}"#, context,
        response("parent", ordinary, extra: #","thread_id":"parent""#, at: inherited),
        snapshot(ordinary, ordinary, at: inherited)
    ]
    try fixture(path, prefix)
    try FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: path)
    let retained = [parseISOUTCTimestamp(older)!, parseISOUTCTimestamp(pruned)!]
    check(scan() == retained, "live parent-only log retains only pruned history")
    try fixture(path, prefix + [
        response("child", ordinary, extra: #","thread_id":"child""#, at: own),
        snapshot(twice, ordinary, at: own)
    ])
    check(scan() == retained + [parseISOUTCTimestamp(own)!],
          "replace a cached parent mirror without removing earlier pruned history")
}

@main
private struct UsageTests {
    static func main() throws {
        let root = CommandLine.arguments[1]
        let config = BackendConfig(
            homeDir: root, cacheDir: root + "/cache", dataDir: root + "/data", configDir: root + "/config",
            codexHomeOverride: root + "/codex", claudeProjectsOverride: root + "/projects",
            agyTranscriptRootsOverride: [root + "/brain", root + "/other/brain"], disableZstd: true
        )
        check(ReportMetric(savedValue: "requests") == .tokens && ReportMetric(savedValue: "tokens") == .tokens,
              "restore old and new token tab preferences")
        check(ReportMetric(savedValue: "cacheHit") == .cacheHit && ReportMetric(savedValue: "") == .apiValue,
              "keep other metric preferences")
        check(formatCompactCount(999_999_999) == "1.0B" && formatCompactCount(10_500_000_000) == "10.5B", "large token labels")
        try testCodex(root)
        try testReports(config)
        try testReindex(config)
        try testDelayedMirror(config)
        try testInheritedMirror(config)
        try testPriceWarnings(config)
        print("PASS: parser, token totals, pricing, chart data, metric preferences, incremental SQLite refresh")
    }
}

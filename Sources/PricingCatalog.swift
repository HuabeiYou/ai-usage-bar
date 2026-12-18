import Darwin
import Foundation

// MARK: - JSON Safe Extractors (Boolean-Safe, matching Python isinstance(..., bool) guards)

func isJSONBool(_ value: Any?) -> Bool {
    guard let num = value as? NSNumber else { return false }
    return CFGetTypeID(num) == CFBooleanGetTypeID()
}

func jsonBool(_ value: Any?) -> Bool? {
    guard let num = value as? NSNumber, CFGetTypeID(num) == CFBooleanGetTypeID() else { return nil }
    return num.boolValue
}

func jsonDouble(_ value: Any?) -> Double? {
    guard let num = value as? NSNumber, CFGetTypeID(num) != CFBooleanGetTypeID() else { return nil }
    let d = num.doubleValue
    return d.isFinite ? d : nil
}

func jsonInt(_ value: Any?) -> Int? {
    guard let num = value as? NSNumber, CFGetTypeID(num) != CFBooleanGetTypeID() else { return nil }
    let d = num.doubleValue
    guard d.isFinite, d >= Double(Int.min), d <= Double(Int.max) else { return nil }
    return Int(d)
}

func jsonStrictInt(_ value: Any?) -> Int? {
    guard let num = value as? NSNumber, CFGetTypeID(num) != CFBooleanGetTypeID() else { return nil }
    let d = num.doubleValue
    guard d.isFinite, d.rounded(.towardZero) == d, d >= Double(Int.min), d <= Double(Int.max) else { return nil }
    return Int(d)
}

/// Upper bound for any single token count or tier threshold read from logs or catalogs.
/// Far beyond any real request; larger values are treated as malformed so that summing token
/// counts cannot realistically overflow `Int` (a trap that would crash every launch-time scan).
let maxSaneTokenCount: Double = 1e12

func nonnegInt(_ value: Any?) -> Int {
    guard let d = jsonDouble(value), d > 0, d <= maxSaneTokenCount else { return 0 }
    return Int(d)
}

func validRate(_ value: Any?, maxRate: Double = 1000.0) -> Double? {
    guard let d = jsonDouble(value), d >= 0.0, d <= maxRate else { return nil }
    return d
}

// MARK: - Pricing Data Models

struct LongCtxTier: Sendable, Equatable {
    let above: Int
    var input: Double?
    var output: Double?
    var cr: Double?
    var cw: Double?
    var cw5m: Double?
    var cw1h: Double?

    func toDict() -> [String: Any] {
        var d: [String: Any] = ["above": above]
        if let input { d["in"] = input }
        if let output { d["out"] = output }
        if let cr { d["cr"] = cr }
        if let cw { d["cw"] = cw }
        if let cw5m { d["cw5m"] = cw5m }
        if let cw1h { d["cw1h"] = cw1h }
        return d
    }
}

struct PricingEntry: Sendable, Equatable {
    var provider: String?
    var source: String
    var input: Double?
    var output: Double?
    var cr: Double?
    var cw: Double?
    var cw5m: Double?
    var cw1h: Double?
    var free: Bool
    var longCtx: [LongCtxTier]

    init(
        provider: String? = nil,
        source: String = "builtin",
        input: Double? = nil,
        output: Double? = nil,
        cr: Double? = nil,
        cw: Double? = nil,
        cw5m: Double? = nil,
        cw1h: Double? = nil,
        free: Bool = false,
        longCtx: [LongCtxTier] = []
    ) {
        self.provider = provider
        self.source = source
        self.input = input
        self.output = output
        self.cr = cr
        self.cw = cw
        self.cw5m = cw5m
        self.cw1h = cw1h
        self.free = free
        self.longCtx = longCtx
    }

    var isPriced: Bool {
        guard let inp = input, let out = output,
              inp.isFinite, out.isFinite,
              inp >= 0, inp <= 1000.0,
              out >= 0, out <= 1000.0 else {
            return false
        }
        if inp == 0.0 && out == 0.0 && !free {
            return false
        }
        return true
    }

    func toDict() -> [String: Any] {
        var d: [String: Any] = ["source": source]
        if let provider { d["provider"] = provider }
        if let input { d["in"] = input }
        if let output { d["out"] = output }
        if let cr { d["cr"] = cr }
        if let cw { d["cw"] = cw }
        if let cw5m { d["cw5m"] = cw5m }
        if let cw1h { d["cw1h"] = cw1h }
        if free { d["free"] = true }
        d["long_ctx"] = longCtx.map { $0.toDict() }
        return d
    }

    static func fromDict(_ raw: [String: Any], defaultSource: String = "cache") -> PricingEntry? {
        let inp = validRate(raw["in"])
        let out = validRate(raw["out"])
        let free = jsonBool(raw["free"]) ?? false
        let entry = PricingEntry(
            provider: (raw["provider"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
            source: (raw["source"] as? String) ?? defaultSource,
            input: inp,
            output: out,
            cr: validRate(raw["cr"]),
            cw: validRate(raw["cw"]),
            cw5m: validRate(raw["cw5m"]),
            cw1h: validRate(raw["cw1h"]),
            free: free,
            longCtx: PricingCatalog.normalizeLongCtx(raw["long_ctx"])
        )
        return entry
    }
}

struct UserPricingConfig: Sendable {
    var models: [String: PricingEntry] = [:]
    var aliases: [String: String] = [:]
    var ignore: Set<String> = []
    var historyRetentionDays: Int? = nil
    var menuBarMode: MenuBarDisplayMode = .all
    var showAvatars: Bool = true
    var language: AppLanguage = .system
    var notifications: NotificationSettings = NotificationSettings()
    var errors: [String] = []
}

struct CatalogCache: Sendable {
    var version: Int = 2
    var source: String = "builtin"
    var fetchedAt: Double? = nil
    var etags: [String: String] = [:]
    var lastAttemptAt: Double? = nil
    var nextAttemptAfter: Double = 0.0
    var failCount: Int = 0
    var lastError: String? = nil
    var misses: [String: Double] = [:]
    var sources: [String: [String: PricingEntry]] = [:]
    var models: [String: PricingEntry] = [:]
}

struct SettingsPatch: Sendable {
    var hasRetention: Bool = false
    var historyRetentionDays: Int? = nil
    var menuBarMode: MenuBarDisplayMode? = nil
    var showAvatars: Bool? = nil
    var language: AppLanguage? = nil
    var notifications: NotificationSettings? = nil
}

struct UsageEventRecord: Sendable {
    let ts: Double
    let model: String
    let promptTokens: Int
    let inp: Int
    let cr: Int
    let cw: Int
    let cw5m: Int
    let cw1h: Int
    let out: Int
}

enum PricingError: LocalizedError {
    case invalidFile(String)
    case invalidSettings(String)
    case ioFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidFile(let msg): msg
        case .invalidSettings(let msg): msg
        case .ioFailed(let msg): msg
        }
    }
}

// MARK: - File Locking & Atomic JSON Writes

enum FileLockResult<T> {
    case acquired(T)
    case wouldBlock
}

func withFileLock<T>(path: String, nonBlocking: Bool = false, body: () throws -> T) throws -> FileLockResult<T> {
    let parent = (path as NSString).deletingLastPathComponent
    if !parent.isEmpty {
        try FileManager.default.createDirectory(atPath: parent, withIntermediateDirectories: true)
    }
    let fd = open(path, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
    guard fd >= 0 else {
        throw PricingError.ioFailed("Failed to open lock file \(path): \(String(cString: strerror(errno)))")
    }
    defer {
        close(fd)
    }
    let flags = nonBlocking ? (LOCK_EX | LOCK_NB) : LOCK_EX
    if flock(fd, flags) != 0 {
        if nonBlocking && errno == EWOULDBLOCK {
            return .wouldBlock
        }
        throw PricingError.ioFailed("Failed to lock \(path): \(String(cString: strerror(errno)))")
    }
    defer {
        flock(fd, LOCK_UN)
    }
    return .acquired(try body())
}

private func cleanupStaleTempFiles(in directory: String, maxAgeSecs: TimeInterval = 3600) {
    let fm = FileManager.default
    guard let entries = try? fm.contentsOfDirectory(atPath: directory) else { return }
    let cutoff = Date().timeIntervalSince1970 - maxAgeSecs
    for name in entries where name.hasPrefix(".tmp-") && name.hasSuffix(".json") {
        let full = directory + "/" + name
        var st = stat()
        if stat(full, &st) == 0 && Double(st.st_mtimespec.tv_sec) < cutoff {
            unlink(full)
        }
    }
}

func atomicWriteJSON(path: String, object: Any) throws {
    // Resolve symlinks if the target already exists so dotfiles symlinks are preserved instead of replaced.
    let targetPath: String = {
        let fm = FileManager.default
        if (try? fm.destinationOfSymbolicLink(atPath: path)) != nil {
            return URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        }
        return path
    }()
    let parent = (targetPath as NSString).deletingLastPathComponent
    let dir = parent.isEmpty ? "." : parent
    try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    cleanupStaleTempFiles(in: dir)

    var data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted])
    data.append(0x0A) // trailing newline

    let template = (dir + "/.tmp-XXXXXX").utf8CString
    var buf = Array(template)
    var fd = buf.withUnsafeMutableBufferPointer { mkstemp($0.baseAddress!) }
    guard fd >= 0 else {
        throw PricingError.ioFailed("mkstemp failed: \(String(cString: strerror(errno)))")
    }
    let tmpBase = String(decoding: buf.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
    let tmpPath = tmpBase + ".json"
    if rename(tmpBase, tmpPath) != 0 {
        close(fd)
        unlink(tmpBase)
        throw PricingError.ioFailed("temp rename failed")
    }

    do {
        try data.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            var written = 0
            while written < rawBuf.count {
                let n = Darwin.write(fd, base.advanced(by: written), rawBuf.count - written)
                if n < 0 {
                    if errno == EINTR { continue }
                    throw PricingError.ioFailed("write failed: \(String(cString: strerror(errno)))")
                }
                written += n
            }
        }
        if fsync(fd) != 0 {
            throw PricingError.ioFailed("fsync failed: \(String(cString: strerror(errno)))")
        }
        close(fd)
        fd = -1
        if rename(tmpPath, targetPath) != 0 {
            unlink(tmpPath)
            throw PricingError.ioFailed("atomic replace failed: \(String(cString: strerror(errno)))")
        }
    } catch {
        if fd >= 0 {
            close(fd)
            fd = -1
        }
        unlink(tmpPath)
        throw error
    }
}

// MARK: - Pricing Catalog Engine

enum PricingCatalog {
    static let liteLLMURL = URL(string: "https://raw.githubusercontent.com/BerriAI/litellm/main/model_prices_and_context_window.json")!
    static let modelsDevURL = URL(string: "https://models.dev/api.json")!
    static let currentCatalogVersion = 4
    static let catalogMaxAgeSecs: Double = 24 * 3600
    static let minSyncCooldownSecs: Double = 15 * 60
    static let missCooldownSecs: Double = 6 * 3600
    static let maxBackoffSecs: Double = 6 * 3600
    static let missRetentionSecs: Double = 7 * 86_400
    static let fetchTimeoutSecs: Double = 5.0
    static let fetchTotalBudgetSecs: Double = 10.0
    static let userAgent = "ai-usage/" + (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev")
    static let defaultIgnoredModels: Set<String> = ["<synthetic>", "codex-auto-review"]
    static let unknownAgyModel = "<unknown-agy-model>"

    private static let safeSuffixRegex = try! NSRegularExpression(
        pattern: #"^(?:-(?:\d{8}|\d{4}-\d{2}-\d{2}|latest|low|medium|high|xhigh|max|minimal|thinking|tiered))+$"#
    )
    private static let liteLLMTierRegex = try! NSRegularExpression(
        pattern: #"^(.+)_above_(\d+)(k|m)?_tokens$"#
    )

    static let builtinPrices: [String: PricingEntry] = [
        "claude-opus-5-5": PricingEntry(
            provider: "anthropic", source: "builtin",
            input: 4.00, output: 20.00, cr: 0.20, cw5m: 5.00, cw1h: 8.00
        ),
        "claude-fable-5-2": PricingEntry(
            provider: "anthropic", source: "builtin",
            input: 8.00, output: 40.00, cr: 0.20, cw5m: 10.00, cw1h: 16.00
        ),
        "claude-sonnet-5-5": PricingEntry(
            provider: "anthropic", source: "builtin",
            input: 2.00, output: 10.00, cr: 0.10, cw5m: 2.50, cw1h: 4.00
        ),
        "claude-haiku-5-5": PricingEntry(
            provider: "anthropic", source: "builtin",
            input: 0.10, output: 0.50, cr: 0.01, cw5m: 0.125, cw1h: 0.20,
            longCtx: [LongCtxTier(above: 100_000, input: 0.50, output: 2.50, cr: 0.05, cw5m: 0.625, cw1h: 1.00)]
        ),
        "claude-opus-4-6": PricingEntry(
            provider: "anthropic", source: "builtin",
            input: 5.00, output: 25.00, cr: 0.50, cw5m: 6.25, cw1h: 10.00
        ),
        "claude-sonnet-4-6": PricingEntry(
            provider: "anthropic", source: "builtin",
            input: 3.00, output: 15.00, cr: 0.30, cw5m: 3.75, cw1h: 6.00
        ),
        "claude-haiku-4-5": PricingEntry(
            provider: "anthropic", source: "builtin",
            input: 1.00, output: 5.00, cr: 0.10, cw5m: 1.25, cw1h: 2.00
        ),
        "gpt-6.3-astra": PricingEntry(
            provider: "openai", source: "builtin",
            input: 8.00, output: 40.00, cr: 0.40, cw: 10.00,
            longCtx: [LongCtxTier(above: 272_000, input: 16.00, output: 60.00, cr: 0.80, cw: 20.00)]
        ),
        "gpt-6.2-sol": PricingEntry(
            provider: "openai", source: "builtin",
            input: 2.00, output: 10.00, cr: 0.10, cw: 2.50,
            longCtx: [LongCtxTier(above: 272_000, input: 4.00, output: 15.00, cr: 0.20, cw: 5.00)]
        ),
        "gpt-6.2-astra": PricingEntry(
            provider: "openai", source: "builtin",
            input: 8.00, output: 40.00, cr: 0.40, cw: 10.00,
            longCtx: [LongCtxTier(above: 272_000, input: 16.00, output: 60.00, cr: 0.80, cw: 20.00)]
        ),
        "gpt-6.1-terra": PricingEntry(
            provider: "openai", source: "builtin",
            input: 1.00, output: 5.00, cr: 0.05, cw: 1.25,
            longCtx: [LongCtxTier(above: 272_000, input: 2.00, output: 7.50, cr: 0.10, cw: 2.50)]
        ),
        "gpt-6-luna": PricingEntry(
            provider: "openai", source: "builtin",
            input: 0.10, output: 0.50, cr: 0.01, cw: 0.125,
            longCtx: [LongCtxTier(above: 272_000, input: 0.20, output: 0.75, cr: 0.02, cw: 0.25)]
        ),
        "gemini-4-carbon": PricingEntry(
            provider: "gemini", source: "builtin",
            input: 4.00, output: 20.00, cr: 0.20
        ),
        "gemini-4-argon": PricingEntry(
            provider: "gemini", source: "builtin",
            input: 4.00, output: 20.00, cr: 0.20
        ),
        "gemini-4-neon": PricingEntry(
            provider: "gemini", source: "builtin",
            input: 3.00, output: 15.00, cr: 0.15
        ),
        "gemini-4-hydrogen": PricingEntry(
            provider: "gemini", source: "builtin",
            input: 1.50, output: 7.50, cr: 0.075
        ),
    ]

    static func normalizeLongCtx(_ raw: Any?) -> [LongCtxTier] {
        guard let list = raw as? [Any] else { return [] }
        var tiers: [LongCtxTier] = []
        for item in list {
            guard let dict = item as? [String: Any],
                  let aboveVal = jsonDouble(dict["above"]),
                  aboveVal > 0, aboveVal <= maxSaneTokenCount else {
                continue
            }
            let tier = LongCtxTier(
                above: Int(aboveVal),
                input: validRate(dict["in"]),
                output: validRate(dict["out"]),
                cr: validRate(dict["cr"]),
                cw: validRate(dict["cw"]),
                cw5m: validRate(dict["cw5m"]),
                cw1h: validRate(dict["cw1h"])
            )
            if tier.input != nil || tier.output != nil || tier.cr != nil
                || tier.cw != nil || tier.cw5m != nil || tier.cw1h != nil {
                tiers.append(tier)
            }
        }
        tiers.sort { $0.above < $1.above }
        return tiers
    }

    // MARK: - Catalog Cache Loading / Saving

    static func loadCatalogCache(config: BackendConfig = .standard) -> CatalogCache {
        autoreleasepool {
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: config.catalogPath)),
                  let raw = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let rawModels = raw["models"] as? [String: Any] else {
                return CatalogCache()
            }

            var cache = CatalogCache()
            cache.version = jsonInt(raw["version"]) ?? 2
            cache.source = (raw["source"] as? String) ?? "builtin"
            cache.fetchedAt = jsonDouble(raw["fetched_at"])
            cache.lastAttemptAt = jsonDouble(raw["last_attempt_at"])
            cache.nextAttemptAfter = jsonDouble(raw["next_attempt_after"]) ?? 0.0
            cache.failCount = jsonInt(raw["fail_count"]) ?? 0
            cache.lastError = raw["last_error"] as? String

            if let rawEtags = raw["etags"] as? [String: Any] {
                for (k, v) in rawEtags {
                    if let s = v as? String { cache.etags[k] = s }
                }
            }
            if let rawMisses = raw["misses"] as? [String: Any] {
                for (k, v) in rawMisses {
                    if let ts = jsonDouble(v) { cache.misses[k] = ts }
                }
            }
            for (k, v) in rawModels {
                if let dict = v as? [String: Any], let entry = PricingEntry.fromDict(dict, defaultSource: "cache") {
                    cache.models[k] = entry
                }
            }
            if let rawSources = raw["sources"] as? [String: Any], !rawSources.isEmpty {
                for src in ["litellm", "models.dev"] {
                    if let srcDict = rawSources[src] as? [String: Any] {
                        var map: [String: PricingEntry] = [:]
                        for (k, v) in srcDict {
                            if let dict = v as? [String: Any], let entry = PricingEntry.fromDict(dict, defaultSource: src) {
                                map[k] = entry
                            }
                        }
                        cache.sources[src] = map
                    }
                }
            } else if !cache.models.isEmpty {
                var bySrc: [String: [String: PricingEntry]] = [:]
                for (k, v) in cache.models where v.source == "litellm" || v.source == "models.dev" {
                    bySrc[v.source, default: [:]][k] = v
                }
                cache.sources = bySrc
            }
            return cache
        }
    }

    static func saveCatalogCache(_ cache: CatalogCache, config: BackendConfig = .standard) {
        autoreleasepool {
            var sourcesDict: [String: Any] = [:]
            for (src, map) in cache.sources {
                var inner: [String: Any] = [:]
                for (k, v) in map { inner[k] = v.toDict() }
                sourcesDict[src] = inner
            }
            var modelsDict: [String: Any] = [:]
            for (k, v) in cache.models { modelsDict[k] = v.toDict() }

            let payload: [String: Any] = [
                "version": cache.version,
                "source": cache.source,
                "fetched_at": cache.fetchedAt ?? NSNull(),
                "etags": cache.etags,
                "last_attempt_at": cache.lastAttemptAt ?? NSNull(),
                "next_attempt_after": cache.nextAttemptAfter,
                "fail_count": cache.failCount,
                "last_error": cache.lastError ?? NSNull(),
                "misses": cache.misses,
                "sources": sourcesDict,
                "models": modelsDict,
            ]
            try? atomicWriteJSON(path: config.catalogPath, object: payload)
        }
    }

    // MARK: - User Settings & Prices Loading

    private static func parseSettingsFields(
        raw: [String: Any],
        sourceLabel: String,
        errors: inout [String]
    ) -> (retentionDays: Int?, menuBarMode: MenuBarDisplayMode?, showAvatars: Bool?, language: AppLanguage?, notifications: NotificationSettings?) {
        var retentionDays: Int? = nil

        if let rawRetObj = raw["history_retention_days"], !(rawRetObj is NSNull) {
            if let rawRet = jsonStrictInt(rawRetObj), rawRet >= 1, rawRet <= 36500 {
                retentionDays = rawRet
            } else {
                errors.append("\(sourceLabel): 'history_retention_days' must be null (keep forever) or an integer (1–36500)")
            }
        }

        var menuBarMode: MenuBarDisplayMode? = nil
        if let rawMode = raw["menu_bar_mode"] as? String {
            menuBarMode = MenuBarDisplayMode(rawValue: rawMode)
        }

        let showAvatars = jsonBool(raw["show_avatars"])

        var language: AppLanguage? = nil
        if let rawLang = raw["language"] as? String {
            language = AppLanguage(rawValue: rawLang)
        }

        var notifications: NotificationSettings? = nil
        if let rawNotif = raw["notifications"] as? [String: Any] {
            notifications = NotificationSettings(
                enabled: jsonBool(rawNotif["enabled"]) ?? false,
                onReset: jsonBool(rawNotif["on_reset"]) ?? true,
                onLowQuota: jsonBool(rawNotif["on_low_quota"]) ?? true,
                onExpiringCredit: jsonBool(rawNotif["on_expiring_credit"]) ?? true
            )
        }

        return (retentionDays, menuBarMode, showAvatars, language, notifications)
    }

    static func loadUserPrices(config: BackendConfig = .standard) -> UserPricingConfig {
        var result = UserPricingConfig()
        var legacyRet: Int? = nil
        let fm = FileManager.default

        if fm.fileExists(atPath: config.pricesPath) {
            var rawDoc: [String: Any]? = nil
            do {
                let data = try Data(contentsOf: URL(fileURLWithPath: config.pricesPath))
                let obj = try JSONSerialization.jsonObject(with: data)
                if let dict = obj as? [String: Any] {
                    rawDoc = dict
                } else {
                    result.errors.append("prices.json: root must be a JSON object")
                }
            } catch {
                result.errors.append("prices.json: \(error.localizedDescription)")
            }

            if let raw = rawDoc {
                if let rawModelsObj = raw["models"], !(rawModelsObj is NSNull) {
                    if let rawModels = rawModelsObj as? [String: Any] {
                        for (modelName, entryObj) in rawModels {
                            let key = modelName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                            guard !key.isEmpty else { continue }
                            guard let entryDict = entryObj as? [String: Any] else {
                                result.errors.append("prices.json: model '\(key)' must be an object")
                                continue
                            }
                            var parsed = PricingEntry(source: "user")
                            var hasAny = false
                            var bad = false
                            for (field, val) in entryDict {
                                if field.hasPrefix("_") || val is NSNull { continue }
                                switch field {
                                case "in", "out", "cr", "cw", "cw5m", "cw1h":
                                    if let rate = validRate(val) {
                                        hasAny = true
                                        switch field {
                                        case "in": parsed.input = rate
                                        case "out": parsed.output = rate
                                        case "cr": parsed.cr = rate
                                        case "cw": parsed.cw = rate
                                        case "cw5m": parsed.cw5m = rate
                                        case "cw1h": parsed.cw1h = rate
                                        default: break
                                        }
                                    } else {
                                        result.errors.append("prices.json: '\(key).\(field)' must be a number (0–1000)")
                                        bad = true
                                    }
                                case "free":
                                    if let b = jsonBool(val) {
                                        parsed.free = b
                                        hasAny = true
                                    } else {
                                        result.errors.append("prices.json: '\(key).free' must be a boolean")
                                        bad = true
                                    }
                                case "provider":
                                    if let s = val as? String {
                                        let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                                        if !trimmed.isEmpty {
                                            parsed.provider = trimmed
                                            hasAny = true
                                        }
                                    }
                                case "long_ctx":
                                    if val is [Any] {
                                        parsed.longCtx = normalizeLongCtx(val)
                                        hasAny = true
                                    } else {
                                        result.errors.append("prices.json: '\(key).long_ctx' must be a list")
                                        bad = true
                                    }
                                default:
                                    break
                                }
                            }
                            if !bad && hasAny {
                                result.models[key] = parsed
                            }
                        }
                    } else {
                        result.errors.append("prices.json: 'models' must be an object")
                    }
                }

                if let rawAliasesObj = raw["aliases"], !(rawAliasesObj is NSNull) {
                    if let rawAliases = rawAliasesObj as? [String: Any] {
                        for (src, dstObj) in rawAliases {
                            let sKey = src.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                            if let dst = dstObj as? String {
                                let dKey = dst.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                                if !sKey.isEmpty && !dKey.isEmpty {
                                    result.aliases[sKey] = dKey
                                } else {
                                    result.errors.append("prices.json: invalid alias '\(src)' -> '\(dst)'")
                                }
                            } else {
                                result.errors.append("prices.json: invalid alias '\(src)'")
                            }
                        }
                    } else {
                        result.errors.append("prices.json: 'aliases' must be an object")
                    }
                }

                if let rawIgnoreObj = raw["ignore"], !(rawIgnoreObj is NSNull) {
                    if let rawIgnore = rawIgnoreObj as? [Any] {
                        for item in rawIgnore {
                            if let s = item as? String {
                                let key = s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                                if !key.isEmpty {
                                    result.ignore.insert(key)
                                } else {
                                    result.errors.append("prices.json: invalid ignore entry ''")
                                }
                            } else {
                                result.errors.append("prices.json: invalid ignore entry")
                            }
                        }
                    } else {
                        result.errors.append("prices.json: 'ignore' must be a list")
                    }
                }

                let parsedLegacy = parseSettingsFields(raw: raw, sourceLabel: "prices.json", errors: &result.errors)
                legacyRet = parsedLegacy.retentionDays
            }
        }

        if fm.fileExists(atPath: config.settingsPath) {
            do {
                let data = try Data(contentsOf: URL(fileURLWithPath: config.settingsPath))
                let obj = try JSONSerialization.jsonObject(with: data)
                if let dict = obj as? [String: Any] {
                    let parsed = parseSettingsFields(raw: dict, sourceLabel: "settings.json", errors: &result.errors)
                    result.historyRetentionDays = parsed.retentionDays
                    if let mode = parsed.menuBarMode {
                        result.menuBarMode = mode
                    }
                    if let show = parsed.showAvatars {
                        result.showAvatars = show
                    }
                    if let lang = parsed.language {
                        result.language = lang
                    }
                    if let notif = parsed.notifications {
                        result.notifications = notif
                    }
                } else {
                    result.errors.append("settings.json: root must be a JSON object")
                }
            } catch {
                result.errors.append("settings.json: \(error.localizedDescription)")
            }
        } else {
            result.historyRetentionDays = legacyRet
        }

        return result
    }

    static func loadAppSettings(config: BackendConfig = .standard) -> AppSettings {
        let userCfg = loadUserPrices(config: config)
        return AppSettings(
            pricesPath: config.pricesPath,
            settingsPath: config.settingsPath,
            dbPath: config.scanDBPath,
            dbSizeBytes: UsageDatabase.dbSizeBytes(config: config),
            historyRetentionDays: userCfg.historyRetentionDays,
            menuBarMode: userCfg.menuBarMode,
            showAvatars: userCfg.showAvatars,
            language: userCfg.language,
            notifications: userCfg.notifications,
            errors: userCfg.errors
        )
    }

    // MARK: - Settings & Prices Mutations

    private static func loadEditableSettingsDoc(config: BackendConfig) throws -> [String: Any] {
        let fm = FileManager.default
        if fm.fileExists(atPath: config.settingsPath) {
            let data = try Data(contentsOf: URL(fileURLWithPath: config.settingsPath))
            guard let dict = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw PricingError.invalidFile("settings.json root must be a JSON object")
            }
            return dict
        }
        var seed: [String: Any] = [:]
        if fm.fileExists(atPath: config.pricesPath) {
            let userCfg = loadUserPrices(config: config)
            if let ret = userCfg.historyRetentionDays {
                seed["history_retention_days"] = ret
            }
        }
        return seed
    }

    @discardableResult
    static func saveSettings(_ patch: SettingsPatch, config: BackendConfig = .standard) throws -> String {
        if patch.hasRetention, let ret = patch.historyRetentionDays {
            guard ret >= 1 && ret <= 36500 else {
                throw PricingError.invalidSettings("history_retention_days must be null or an integer (1–36500)")
            }
        }

        _ = try withFileLock(path: config.settingsLockPath) {
            var doc = try loadEditableSettingsDoc(config: config)
            if patch.hasRetention {
                if let ret = patch.historyRetentionDays {
                    doc["history_retention_days"] = ret
                } else {
                    doc.removeValue(forKey: "history_retention_days")
                }
            }
            if let mode = patch.menuBarMode {
                doc["menu_bar_mode"] = mode.rawValue
            }
            if let show = patch.showAvatars {
                doc["show_avatars"] = show
            }
            if let lang = patch.language {
                doc["language"] = lang.rawValue
            }
            if let notif = patch.notifications {
                doc["notifications"] = [
                    "enabled": notif.enabled,
                    "on_reset": notif.onReset,
                    "on_low_quota": notif.onLowQuota,
                    "on_expiring_credit": notif.onExpiringCredit,
                ]
            }
            try atomicWriteJSON(path: config.settingsPath, object: doc)
        }
        return config.settingsPath
    }

    private static func loadEditablePricesDoc(config: BackendConfig) throws -> [String: Any] {
        let fm = FileManager.default
        if !fm.fileExists(atPath: config.pricesPath) {
            return ["models": [String: Any](), "aliases": [String: Any](), "ignore": [Any]()]
        }
        let data = try Data(contentsOf: URL(fileURLWithPath: config.pricesPath))
        guard var doc = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw PricingError.invalidFile("prices.json root must be a JSON object")
        }
        if doc["models"] == nil { doc["models"] = [String: Any]() }
        if doc["aliases"] == nil { doc["aliases"] = [String: Any]() }
        if doc["ignore"] == nil { doc["ignore"] = [Any]() }
        guard doc["models"] is [String: Any],
              doc["aliases"] is [String: Any],
              doc["ignore"] is [Any] else {
            throw PricingError.invalidFile("prices.json must have object 'models'/'aliases' and list 'ignore'")
        }
        return doc
    }

    @discardableResult
    private static func mutatePricesDoc(config: BackendConfig, _ mutator: (inout [String: Any]) throws -> Void) throws -> String {
        _ = try withFileLock(path: config.pricesLockPath) {
            var doc = try loadEditablePricesDoc(config: config)
            try mutator(&doc)
            try atomicWriteJSON(path: config.pricesPath, object: doc)
        }
        return config.pricesPath
    }

    @discardableResult
    static func ensurePricesFile(config: BackendConfig = .standard) throws -> String {
        try mutatePricesDoc(config: config) { _ in }
    }

    @discardableResult
    static func addPriceStubs(_ modelNames: [String], config: BackendConfig = .standard) throws -> String {
        try mutatePricesDoc(config: config) { doc in
            let userCfg = loadUserPrices(config: config)
            let catalog = buildEffectiveCatalog(cache: loadCatalogCache(config: config), userCfg: userCfg)
            var models = (doc["models"] as? [String: Any]) ?? [:]
            for raw in modelNames {
                let key = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                guard !key.isEmpty, models[key] == nil else { continue }
                var stub: [String: Any] = [
                    "in": NSNull(),
                    "out": NSNull(),
                    "cr": NSNull(),
                ]
                if let hint = findSimilarHint(model: key, catalog: catalog) {
                    stub["_similar"] = hint
                }
                if key.hasPrefix("claude-") {
                    stub["cw5m"] = NSNull()
                    stub["cw1h"] = NSNull()
                } else if !key.hasPrefix("gemini-") {
                    stub["cw"] = NSNull()
                }
                models[key] = stub
            }
            doc["models"] = models
        }
    }

    @discardableResult
    static func ignoreModels(_ modelNames: [String], config: BackendConfig = .standard) throws -> String {
        try mutatePricesDoc(config: config) { doc in
            var existing: [String] = []
            var seen = Set<String>()
            if let arr = doc["ignore"] as? [Any] {
                for item in arr {
                    if let s = item as? String {
                        let k = s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                        if !k.isEmpty && seen.insert(k).inserted {
                            existing.append(k)
                        }
                    }
                }
            }
            for raw in modelNames {
                let key = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if !key.isEmpty && seen.insert(key).inserted {
                    existing.append(key)
                }
            }
            doc["ignore"] = existing
        }
    }

    private static func similarityScore(_ a: String, _ b: String) -> Double {
        let aChars = Array(a)
        let bChars = Array(b)
        guard !aChars.isEmpty && !bChars.isEmpty else { return 0 }
        let m = aChars.count
        let n = bChars.count
        var prev = Array(0...n)
        var curr = Array(repeating: 0, count: n + 1)
        for i in 1...m {
            curr[0] = i
            for j in 1...n {
                let cost = aChars[i - 1] == bChars[j - 1] ? 0 : 1
                curr[j] = min(prev[j] + 1, curr[j - 1] + 1, prev[j - 1] + cost)
            }
            swap(&prev, &curr)
        }
        let dist = prev[n]
        return 1.0 - Double(dist) / Double(max(m, n))
    }

    private static func findSimilarHint(model: String, catalog: [String: PricingEntry]) -> String? {
        let keys = catalog.compactMap { $0.value.isPriced ? $0.key : nil }
        let prefix = model.split(separator: "-", maxSplits: 1).count > 1
            ? String(model.split(separator: "-", maxSplits: 1)[0]) + "-"
            : ""
        let sameVendor = prefix.isEmpty ? [] : keys.filter { $0.hasPrefix(prefix) }
        let pool = sameVendor.isEmpty ? keys : sameVendor
        func bestMatch(in candidates: [String]) -> String? {
            var bestKey: String?
            var bestScore = 0.35
            for cand in candidates {
                let score = similarityScore(model, cand)
                if score > bestScore {
                    bestScore = score
                    bestKey = cand
                }
            }
            return bestKey
        }
        guard let best = bestMatch(in: pool) ?? (sameVendor.isEmpty ? nil : bestMatch(in: keys)),
              let e = catalog[best],
              let inp = e.input, let out = e.output else {
            return nil
        }
        var parts = ["in: \(inp)", "out: \(out)"]
        if let cr = e.cr { parts.append("cr: \(cr)") }
        if let cw5m = e.cw5m { parts.append("cw5m: \(cw5m)") }
        if let cw1h = e.cw1h { parts.append("cw1h: \(cw1h)") }
        if let cw = e.cw { parts.append("cw: \(cw)") }
        return "\(best) (\(parts.joined(separator: ", ")))"
    }

    // MARK: - Merging & Effective Catalog

    private static func mergeRemoteOverBuiltin(_ builtin: PricingEntry?, remote: PricingEntry) -> PricingEntry {
        guard let builtin else { return remote }
        var merged = builtin
        if let p = remote.provider { merged.provider = p }
        merged.source = remote.source
        if let v = remote.input { merged.input = v }
        if let v = remote.output { merged.output = v }
        if let v = remote.cr { merged.cr = v }
        if let v = remote.cw { merged.cw = v }
        if let v = remote.cw5m { merged.cw5m = v }
        if let v = remote.cw1h { merged.cw1h = v }
        if !remote.longCtx.isEmpty {
            merged.longCtx = remote.longCtx
        } else if remote.input != builtin.input || remote.output != builtin.output {
            merged.longCtx = []
        }
        return merged
    }

    static func buildEffectiveCatalog(cache: CatalogCache, userCfg: UserPricingConfig) -> [String: PricingEntry] {
        var merged = builtinPrices
        for (key, entry) in cache.models where entry.isPriced {
            let norm = key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            merged[norm] = mergeRemoteOverBuiltin(merged[norm], remote: entry)
        }
        for (key, override) in userCfg.models {
            var base = merged[key] ?? PricingEntry(source: "user")
            if let v = override.provider { base.provider = v }
            if let v = override.input { base.input = v }
            if let v = override.output { base.output = v }
            if let v = override.cr { base.cr = v }
            if let v = override.cw { base.cw = v }
            if let v = override.cw5m { base.cw5m = v }
            if let v = override.cw1h { base.cw1h = v }
            if override.free { base.free = true }
            if !override.longCtx.isEmpty { base.longCtx = override.longCtx }
            if base.free {
                base.input = 0.0
                base.output = 0.0
                base.cr = 0.0
                base.cw = 0.0
                base.cw5m = 0.0
                base.cw1h = 0.0
                base.longCtx = []
            }
            if base.isPriced {
                base.source = "user"
                merged[key] = base
            }
        }
        return merged
    }

    // MARK: - Streaming Top-Level JSON Scanner (Low-Memory Catalog Parsing)

    /// Iterates over top-level `"key": value` pairs of a JSON root object without
    /// materializing the entire 5–7 MB catalog into an Objective-C NSDictionary tree.
    private static func streamTopLevelJSONObjectEntries(
        in data: Data,
        onEntry: (String, Data) -> Void
    ) throws {
        try data.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.bindMemory(to: UInt8.self).baseAddress else {
                throw PricingError.invalidFile("Empty JSON payload")
            }
            let count = rawBuf.count
            var i = 0

            func skipWhitespace() {
                while i < count {
                    let c = base[i]
                    if c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D {
                        i += 1
                    } else {
                        break
                    }
                }
            }

            func parseStringToken() throws -> String {
                guard i < count, base[i] == 0x22 else { // '"'
                    throw PricingError.invalidFile("Expected JSON string key")
                }
                let start = i
                i += 1
                var hasEscape = false
                while i < count {
                    let c = base[i]
                    if c == 0x5C { // '\'
                        hasEscape = true
                        i += 2
                        continue
                    }
                    if c == 0x22 { // '"'
                        let end = i
                        i += 1
                        if !hasEscape {
                            let slice = UnsafeBufferPointer(start: base.advanced(by: start + 1), count: end - start - 1)
                            return String(decoding: slice, as: UTF8.self)
                        } else {
                            let sliceData = Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: base.advanced(by: start)), count: end - start + 1, deallocator: .none)
                            if let s = (try? JSONSerialization.jsonObject(with: sliceData, options: .fragmentsAllowed)) as? String {
                                return s
                            }
                            let fallback = UnsafeBufferPointer(start: base.advanced(by: start + 1), count: end - start - 1)
                            return String(decoding: fallback, as: UTF8.self)
                        }
                    }
                    i += 1
                }
                throw PricingError.invalidFile("Unterminated JSON string")
            }

            func skipValue() throws -> (Int, Int) {
                skipWhitespace()
                guard i < count else {
                    throw PricingError.invalidFile("Unexpected EOF while reading JSON value")
                }
                let start = i
                let first = base[i]
                if first == 0x7B || first == 0x5B { // '{' or '['
                    var depth = 0
                    var inString = false
                    while i < count {
                        let c = base[i]
                        if inString {
                            if c == 0x5C {
                                i += 2
                                continue
                            } else if c == 0x22 {
                                inString = false
                            }
                        } else {
                            if c == 0x22 {
                                inString = true
                            } else if c == 0x7B || c == 0x5B {
                                depth += 1
                            } else if c == 0x7D || c == 0x5D {
                                depth -= 1
                                if depth == 0 {
                                    i += 1
                                    return (start, i)
                                }
                            }
                        }
                        i += 1
                    }
                    throw PricingError.invalidFile("Unterminated JSON container")
                } else if first == 0x22 { // '"'
                    _ = try parseStringToken()
                    return (start, i)
                } else {
                    while i < count {
                        let c = base[i]
                        if c == 0x2C || c == 0x7D || c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D {
                            break
                        }
                        i += 1
                    }
                    return (start, i)
                }
            }

            skipWhitespace()
            guard i < count, base[i] == 0x7B else { // '{'
                throw PricingError.invalidFile("Root is not a JSON object")
            }
            i += 1

            while true {
                skipWhitespace()
                guard i < count else {
                    throw PricingError.invalidFile("Unterminated root JSON object")
                }
                if base[i] == 0x7D { // '}'
                    break
                }
                let key = try parseStringToken()
                skipWhitespace()
                guard i < count, base[i] == 0x3A else { // ':'
                    throw PricingError.invalidFile("Expected ':' after JSON key")
                }
                i += 1
                let (vStart, vEnd) = try skipValue()
                let sliceData = Data(
                    bytesNoCopy: UnsafeMutableRawPointer(mutating: base.advanced(by: vStart)),
                    count: vEnd - vStart,
                    deallocator: .none
                )
                onEntry(key, sliceData)

                skipWhitespace()
                guard i < count else {
                    throw PricingError.invalidFile("Unterminated root JSON object")
                }
                if base[i] == 0x2C { // ','
                    i += 1
                    continue
                } else if base[i] == 0x7D { // '}'
                    break
                } else {
                    throw PricingError.invalidFile("Expected ',' or '}' in root JSON object")
                }
            }
        }
    }

    private static let coreProviders: Set<String> = ["openai", "anthropic", "gemini"]
    private static let liteLLMSupportedProviders: Set<String> = [
        "openai", "anthropic", "gemini",
        "deepseek", "xai", "mistral", "zai", "zhipuai", "moonshot", "minimax",
    ]
    private static let modelsDevAggregatorProviders: Set<String> = ["openrouter", "vercel"]
    private static let modelsDevProviderMap: [(src: String, canonical: String)] = [
        ("openrouter", "openrouter"),
        ("vercel", "vercel"),
        ("zhipuai", "zhipuai"),
        ("zai", "zhipuai"),
        ("deepseek", "deepseek"),
        ("xai", "xai"),
        ("mistral", "mistral"),
        ("meta", "meta"),
        ("xiaomi", "xiaomi"),
        ("moonshotai", "moonshotai"),
        ("minimax", "minimax"),
        ("alibaba", "alibaba"),
        ("openai", "openai"),
        ("anthropic", "anthropic"),
        ("google", "gemini"),
    ]
    private static let modelsDevProviderLookup: [String: (canonical: String, priority: Int)] = {
        var map: [String: (String, Int)] = [:]
        for (idx, item) in modelsDevProviderMap.enumerated() {
            map[item.src] = (item.canonical, idx)
        }
        return map
    }()

    // MARK: - Remote Catalog Parsing & Sync (LiteLLM + models.dev)

    static func parseLiteLLMCatalog(_ data: Data) throws -> [String: PricingEntry] {
        var models: [String: PricingEntry] = [:]
        var entryIsCore: [String: Bool] = [:]
        var coreSeen = Set<String>()

        try streamTopLevelJSONObjectEntries(in: data) { rawKey, valueData in
            autoreleasepool {
                guard valueData.first == 0x7B, // '{'
                      let entry = (try? JSONSerialization.jsonObject(with: valueData)) as? [String: Any],
                      let rawProv = entry["litellm_provider"] as? String else {
                    return
                }
                let prov = rawProv == "zai" ? "zhipuai" : rawProv
                guard liteLLMSupportedProviders.contains(rawProv),
                      let mode = entry["mode"] as? String,
                      (mode == "chat" || mode == "responses") else {
                    return
                }
                var key = rawKey.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                for prefix in ["\(rawProv)/", "\(prov)/", "google/"] {
                    if key.hasPrefix(prefix) {
                        key = String(key.dropFirst(prefix.count))
                        break
                    }
                }
                guard !key.isEmpty, !key.contains("/"), !key.contains(":") else { return }
                let isCore = coreProviders.contains(prov)
                if !isCore, entryIsCore[key] == true {
                    return
                }
                guard let rawIn = validRate(entry["input_cost_per_token"], maxRate: 1.0),
                      let rawOut = validRate(entry["output_cost_per_token"], maxRate: 1.0) else {
                    return
                }
                let inp = roundHalfToEven(rawIn * 1_000_000, places: 6)
                let out = roundHalfToEven(rawOut * 1_000_000, places: 6)
                guard inp <= 1000.0, out <= 1000.0, !(inp == 0.0 && out == 0.0) else { return }

                var rec = PricingEntry(provider: prov, source: "litellm", input: inp, output: out)
                if let rawCR = validRate(entry["cache_read_input_token_cost"], maxRate: 1.0) {
                    rec.cr = roundHalfToEven(rawCR * 1_000_000, places: 6)
                }
                if let rawCW = validRate(entry["cache_creation_input_token_cost"], maxRate: 1.0) {
                    let cwVal = roundHalfToEven(rawCW * 1_000_000, places: 6)
                    if prov == "anthropic" {
                        rec.cw5m = cwVal
                    } else {
                        rec.cw = cwVal
                    }
                }
                if prov == "anthropic",
                   let rawCW1h = validRate(entry["cache_creation_input_token_cost_above_1hr"], maxRate: 1.0) {
                    rec.cw1h = roundHalfToEven(rawCW1h * 1_000_000, places: 6)
                }

                var tiersByAbove: [Int: LongCtxTier] = [:]
                for (field, fval) in entry {
                    let nsField = field as NSString
                    let range = NSRange(location: 0, length: nsField.length)
                    guard let m = liteLLMTierRegex.firstMatch(in: field, range: range) else { continue }
                    let metric = nsField.substring(with: m.range(at: 1))
                    let numStr = nsField.substring(with: m.range(at: 2))
                    let unit = m.range(at: 3).location != NSNotFound ? nsField.substring(with: m.range(at: 3)) : nil
                    guard let rate = validRate(fval, maxRate: 1.0), let baseNum = Int(numStr) else { continue }
                    let mult = unit == "m" ? 1_000_000 : (unit == "k" ? 1_000 : 1)
                    let above = baseNum * mult
                    let scaled = roundHalfToEven(rate * 1_000_000, places: 6)
                    var tier = tiersByAbove[above] ?? LongCtxTier(above: above)
                    switch metric {
                    case "input_cost_per_token": tier.input = scaled
                    case "output_cost_per_token": tier.output = scaled
                    case "cache_read_input_token_cost": tier.cr = scaled
                    case "cache_creation_input_token_cost":
                        if prov == "anthropic" { tier.cw5m = scaled } else { tier.cw = scaled }
                    case "cache_creation_input_token_cost_above_1hr" where prov == "anthropic":
                        tier.cw1h = scaled
                    default:
                        continue
                    }
                    tiersByAbove[above] = tier
                }
                rec.longCtx = tiersByAbove.values.sorted { $0.above < $1.above }
                models[key] = rec
                entryIsCore[key] = isCore
                if isCore {
                    coreSeen.insert(prov)
                }
            }
        }

        if models.count < 50 || coreSeen != coreProviders {
            throw PricingError.invalidFile("LiteLLM catalog failed sanity check (\(models.count) models)")
        }
        return models
    }

    static func parseModelsDevCatalog(_ data: Data) throws -> [String: PricingEntry] {
        var models: [String: PricingEntry] = [:]
        var modelPriority: [String: Int] = [:]
        var coreSeen = Set<String>()

        try streamTopLevelJSONObjectEntries(in: data) { srcProv, valueData in
            guard let provInfo = modelsDevProviderLookup[srcProv] else { return }
            let isAggregator = modelsDevAggregatorProviders.contains(srcProv)
            let baseProv = provInfo.canonical
            let priority = provInfo.priority
            autoreleasepool {
                guard valueData.first == 0x7B,
                      let provObj = (try? JSONSerialization.jsonObject(with: valueData)) as? [String: Any],
                      let rawModels = provObj["models"] as? [String: Any] else {
                    return
                }
                for (rawID, val) in rawModels {
                    guard let entry = val as? [String: Any],
                          let cost = entry["cost"] as? [String: Any] else {
                        continue
                    }
                    var key = rawID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    guard !key.isEmpty, !key.contains(":") else { continue }
                    var prov = baseProv
                    if isAggregator {
                        if let slashIdx = key.lastIndex(of: "/") {
                            let prefix = String(key[..<slashIdx])
                            key = String(key[key.index(after: slashIdx)...])
                            if !prefix.isEmpty && !prefix.contains("/") {
                                prov = prefix == "google" ? "gemini" : (prefix == "zai" || prefix == "z-ai" ? "zhipuai" : prefix)
                            }
                        }
                    } else if key.contains("/") {
                        continue
                    }
                    guard !key.isEmpty, !key.contains("/") else { continue }
                    if let prevPrio = modelPriority[key], prevPrio > priority {
                        continue
                    }
                    guard let inp = validRate(cost["input"]),
                          let out = validRate(cost["output"]),
                          !(inp == 0.0 && out == 0.0) else {
                        continue
                    }
                    var rec = PricingEntry(
                        provider: prov,
                        source: "models.dev",
                        input: roundHalfToEven(inp, places: 6),
                        output: roundHalfToEven(out, places: 6)
                    )
                    if let cr = validRate(cost["cache_read"]) {
                        rec.cr = roundHalfToEven(cr, places: 6)
                    }
                    if let cw = validRate(cost["cache_write"]) {
                        if prov == "anthropic" {
                            rec.cw5m = roundHalfToEven(cw, places: 6)
                        } else {
                            rec.cw = roundHalfToEven(cw, places: 6)
                        }
                    }
                    var tiers: [LongCtxTier] = []
                    if let rawTiers = cost["tiers"] as? [Any] {
                        for item in rawTiers {
                            guard let tDict = item as? [String: Any],
                                  let tInfo = tDict["tier"] as? [String: Any],
                                  (tInfo["type"] as? String) == "context",
                                  let size = jsonDouble(tInfo["size"]),
                                  size > 0 else {
                                continue
                            }
                            let cwVal = validRate(tDict["cache_write"]).map { roundHalfToEven($0, places: 6) }
                            let tier = LongCtxTier(
                                above: Int(size),
                                input: validRate(tDict["input"]).map { roundHalfToEven($0, places: 6) },
                                output: validRate(tDict["output"]).map { roundHalfToEven($0, places: 6) },
                                cr: validRate(tDict["cache_read"]).map { roundHalfToEven($0, places: 6) },
                                cw: prov == "anthropic" ? nil : cwVal,
                                cw5m: prov == "anthropic" ? cwVal : nil,
                                cw1h: nil
                            )
                            if tier.input != nil || tier.output != nil || tier.cr != nil || tier.cw != nil || tier.cw5m != nil {
                                tiers.append(tier)
                            }
                        }
                    }
                    tiers.sort { $0.above < $1.above }
                    rec.longCtx = tiers
                    models[key] = rec
                    modelPriority[key] = priority
                    if coreProviders.contains(prov) {
                        coreSeen.insert(prov)
                    }
                }
            }
        }

        if models.count < 30 || coreSeen != coreProviders {
            throw PricingError.invalidFile("models.dev catalog failed sanity check (\(models.count) models)")
        }
        return models
    }

    private static func combineSourceSnapshots(_ sources: [String: [String: PricingEntry]]) -> [String: PricingEntry] {
        var merged: [String: PricingEntry] = [:]
        if let md = sources["models.dev"] {
            for (k, v) in md { merged[k] = v }
        }
        if let lt = sources["litellm"] {
            for (k, v) in lt { merged[k] = v }
        }
        return merged
    }

    private static func needsCatalogSync(cache: CatalogCache, unpricedModels: Set<String>, now: Double, force: Bool) -> Bool {
        if force { return true }
        if cache.version < currentCatalogVersion && cache.failCount == 0 { return true }
        if now < cache.nextAttemptAfter { return false }
        guard let fetchedAt = cache.fetchedAt, !cache.models.isEmpty else { return true }
        if now - fetchedAt > catalogMaxAgeSecs { return true }
        for model in unpricedModels {
            guard let lastMiss = cache.misses[model], now - lastMiss <= missCooldownSecs else {
                return true
            }
        }
        return false
    }

    private static func fetchURL(url: URL, etag: String?, timeout: TimeInterval) async throws -> (data: Data?, etag: String?, notModified: Bool) {
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: max(1.0, timeout))
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if let etag, !etag.isEmpty {
            req.setValue(etag, forHTTPHeaderField: "If-None-Match")
        }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = max(1.0, timeout)
        config.timeoutIntervalForResource = max(1.0, timeout)
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }

        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw PricingError.ioFailed("Non-HTTP response")
        }
        if http.statusCode == 304 {
            return (nil, etag, true)
        }
        guard (200..<300).contains(http.statusCode) else {
            throw PricingError.ioFailed("HTTP \(http.statusCode)")
        }
        let newEtag = http.value(forHTTPHeaderField: "ETag")
        return (data, newEtag, false)
    }

    static func syncCatalog(
        unpricedModels: Set<String>,
        userCfg: UserPricingConfig,
        force: Bool = false,
        offline: Bool = false,
        config: BackendConfig = .standard
    ) async -> (cache: CatalogCache, verified: Bool) {
        var cache = loadCatalogCache(config: config)
        if offline {
            return (cache, false)
        }
        let nowCheck = Date().timeIntervalSince1970
        if !needsCatalogSync(cache: cache, unpricedModels: unpricedModels, now: nowCheck, force: force) {
            return (cache, false)
        }

        try? FileManager.default.createDirectory(atPath: config.cacheDir, withIntermediateDirectories: true)
        let lockFd = open(config.catalogLockPath, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
        guard lockFd >= 0 else {
            return (cache, false)
        }
        defer { close(lockFd) }
        guard flock(lockFd, LOCK_EX | LOCK_NB) == 0 else {
            return (loadCatalogCache(config: config), false)
        }
        defer { flock(lockFd, LOCK_UN) }

        cache = loadCatalogCache(config: config)
        let now = Date().timeIntervalSince1970
        if !needsCatalogSync(cache: cache, unpricedModels: unpricedModels, now: now, force: force) {
            return (cache, false)
        }

        let deadline = Date().timeIntervalSince1970 + fetchTotalBudgetSecs
        var etags = cache.etags
        var sources = cache.sources
        var litellmOK = false
        var modelsDevAttempted = false
        var modelsDevOK = false
        var errors: [String] = []

        let schemaUpgraded = cache.version < currentCatalogVersion

        // 1) Primary: LiteLLM
        var rem = deadline - Date().timeIntervalSince1970
        if rem > 0.5 {
            do {
                let hasLt = !(sources["litellm"]?.isEmpty ?? true)
                let useEtag = (hasLt && !schemaUpgraded) ? etags["litellm"] : nil
                let res = try await fetchURL(url: liteLLMURL, etag: useEtag, timeout: min(fetchTimeoutSecs, rem))
                if res.notModified {
                    litellmOK = true
                } else if let data = res.data {
                    sources["litellm"] = try parseLiteLLMCatalog(data)
                    litellmOK = true
                    if let newEtag = res.etag { etags["litellm"] = newEtag }
                }
            } catch {
                errors.append("LiteLLM: \(error.localizedDescription)")
            }
        }

        var probeCache = cache
        probeCache.models = combineSourceSnapshots(sources)
        let probeEffective = buildEffectiveCatalog(cache: probeCache, userCfg: userCfg)
        let stillMissing = unpricedModels.filter {
            resolveModel($0, catalog: probeEffective, userCfg: userCfg).status == .unpriced
        }

        // 2) Fallback / supplement: models.dev
        let needModelsDev = !litellmOK || !stillMissing.isEmpty || schemaUpgraded
        rem = deadline - Date().timeIntervalSince1970
        if needModelsDev {
            modelsDevAttempted = true
            if rem <= 0.5 {
                errors.append("models.dev: timed out")
            } else {
                do {
                    let hasMd = !(sources["models.dev"]?.isEmpty ?? true)
                    let useEtag = (hasMd && !schemaUpgraded) ? etags["models.dev"] : nil
                    let res = try await fetchURL(url: modelsDevURL, etag: useEtag, timeout: min(fetchTimeoutSecs, rem))
                    if res.notModified {
                        modelsDevOK = true
                    } else if let data = res.data {
                        sources["models.dev"] = try parseModelsDevCatalog(data)
                        modelsDevOK = true
                        if let newEtag = res.etag { etags["models.dev"] = newEtag }
                    }
                } catch {
                    errors.append("models.dev: \(error.localizedDescription)")
                }
            }
        }

        let allNeededOK = litellmOK && (!modelsDevAttempted || modelsDevOK)
        if allNeededOK {
            cache.version = currentCatalogVersion
        }
        cache.lastAttemptAt = now
        cache.etags = etags
        cache.sources = sources
        if litellmOK || modelsDevOK {
            let mergedRemote = combineSourceSnapshots(sources)
            if !mergedRemote.isEmpty {
                cache.models = mergedRemote
            }
            let hasLt = !(sources["litellm"]?.isEmpty ?? true)
            let hasMd = !(sources["models.dev"]?.isEmpty ?? true)
            if hasLt && hasMd {
                cache.source = "litellm+models.dev"
            } else if hasLt {
                cache.source = "litellm"
            } else if hasMd {
                cache.source = "models.dev"
            } else {
                cache.source = "builtin"
            }
            cache.fetchedAt = now
            cache.failCount = allNeededOK ? 0 : (cache.failCount + 1)
            cache.lastError = allNeededOK ? nil : errors.joined(separator: "; ")
            cache.nextAttemptAfter = now + minSyncCooldownSecs

            let finalEffective = buildEffectiveCatalog(cache: cache, userCfg: userCfg)
            var misses = cache.misses.filter { now - $0.value <= missRetentionSecs }
            for m in unpricedModels {
                if resolveModel(m, catalog: finalEffective, userCfg: userCfg).status != .unpriced {
                    misses.removeValue(forKey: m)
                } else if allNeededOK {
                    misses[m] = now
                }
            }
            cache.misses = misses
        } else {
            let fc = cache.failCount + 1
            cache.failCount = fc
            cache.lastError = errors.isEmpty ? "catalog fetch failed" : errors.joined(separator: "; ")
            let expFactor = pow(2.0, Double(min(fc - 1, 10)))
            let backoff = min(maxBackoffSecs, minSyncCooldownSecs * expFactor)
            cache.nextAttemptAfter = now + backoff
        }

        saveCatalogCache(cache, config: config)
        return (cache, allNeededOK)
    }

    static func pricingMetadata(
        cache: CatalogCache,
        userCfg: UserPricingConfig,
        updateVerified: Bool = false,
        config: BackendConfig = .standard
    ) -> PricingInfo {
        var fetchedDt: Date? = nil
        var ageHours: Double? = nil
        if let ts = cache.fetchedAt, ts > 0 {
            fetchedDt = Date(timeIntervalSince1970: ts)
            let rawHours = max(0.0, (Date().timeIntervalSince1970 - ts) / 3600.0)
            ageHours = roundHalfToEven(rawHours, places: 1)
        }
        let source = cache.models.isEmpty ? "builtin" : (cache.source.isEmpty ? "builtin" : cache.source)
        return PricingInfo(
            source: source,
            fetchedAt: fetchedDt,
            ageHours: ageHours,
            lastError: cache.lastError,
            pricesPath: config.pricesPath,
            configErrors: userCfg.errors,
            updateVerified: updateVerified
        )
    }

    // MARK: - Model Resolution & Cost Calculation

    enum ModelResolutionStatus {
        case priced
        case unpriced
        case ignored
    }

    struct ResolvedModel {
        let status: ModelResolutionStatus
        let key: String?
        let entry: PricingEntry?
    }

    private static func resolveNormalizedKey(
        _ initialKey: String,
        catalog: [String: PricingEntry],
        userCfg: UserPricingConfig,
        ignored: Set<String>
    ) -> ResolvedModel {
        var key = initialKey
        var seen: Set<String> = [key]
        while let nxt = userCfg.aliases[key] {
            if seen.contains(nxt) { break }
            seen.insert(nxt)
            key = nxt
            if ignored.contains(key) {
                return ResolvedModel(status: .ignored, key: nil, entry: nil)
            }
        }

        if let entry = catalog[key], entry.isPriced {
            return ResolvedModel(status: .priced, key: key, entry: entry)
        }

        var bestKey: String? = nil
        var bestEntry: PricingEntry? = nil
        for (candKey, candEntry) in catalog {
            guard candEntry.isPriced, candKey.count < key.count, key.hasPrefix(candKey) else {
                continue
            }
            let suffix = String(key.dropFirst(candKey.count))
            let nsSuffix = suffix as NSString
            let range = NSRange(location: 0, length: nsSuffix.length)
            if safeSuffixRegex.firstMatch(in: suffix, range: range) != nil {
                if bestKey == nil || candKey.count > bestKey!.count {
                    bestKey = candKey
                    bestEntry = candEntry
                }
            }
        }
        if let bestKey, let bestEntry {
            return ResolvedModel(status: .priced, key: bestKey, entry: bestEntry)
        }
        return ResolvedModel(status: .unpriced, key: key, entry: nil)
    }

    static func resolveModel(
        _ rawModel: String,
        catalog: [String: PricingEntry],
        userCfg: UserPricingConfig
    ) -> ResolvedModel {
        let key = rawModel.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !key.isEmpty else {
            return ResolvedModel(status: .ignored, key: nil, entry: nil)
        }
        let ignored = defaultIgnoredModels.union(userCfg.ignore)
        if ignored.contains(key) {
            return ResolvedModel(status: .ignored, key: nil, entry: nil)
        }
        if key == unknownAgyModel {
            return ResolvedModel(status: .unpriced, key: key, entry: nil)
        }

        let direct = resolveNormalizedKey(key, catalog: catalog, userCfg: userCfg, ignored: ignored)
        if direct.status != .unpriced {
            return direct
        }

        // Handle gateway-prefixed model names such as "zhipu/glm-5.3-flash" or "meta/muse-spark-1.3".
        if let slashIdx = key.lastIndex(of: "/") {
            let bare = String(key[key.index(after: slashIdx)...])
            if !bare.isEmpty {
                if ignored.contains(bare) {
                    return ResolvedModel(status: .ignored, key: nil, entry: nil)
                }
                let stripped = resolveNormalizedKey(bare, catalog: catalog, userCfg: userCfg, ignored: ignored)
                if stripped.status != .unpriced {
                    return stripped
                }
            }
        }
        return direct
    }

    struct EffectiveRates {
        let rIn: Double
        let rCr: Double
        let rCw: Double
        let rCw5m: Double
        let rCw1h: Double
        let rOut: Double
    }

    static func effectiveRatesForRequest(
        entry: PricingEntry,
        promptTokens: Int,
        isAnthropic: Bool
    ) -> EffectiveRates {
        if entry.free {
            return EffectiveRates(rIn: 0, rCr: 0, rCw: 0, rCw5m: 0, rCw1h: 0, rOut: 0)
        }
        let baseIn = entry.input ?? 0.0
        let baseOut = entry.output ?? 0.0
        let baseCr = entry.cr ?? baseIn
        let baseCw = entry.cw ?? entry.cw5m ?? baseIn
        let baseCw5m: Double
        let baseCw1h: Double
        if isAnthropic {
            baseCw5m = entry.cw5m ?? entry.cw ?? (baseIn * 1.25)
            baseCw1h = entry.cw1h ?? (baseIn * 2.0)
        } else {
            baseCw5m = baseCw
            baseCw1h = baseCw
        }

        var tier: LongCtxTier? = nil
        for cand in entry.longCtx where promptTokens > cand.above {
            tier = cand
        }
        guard let tier else {
            return EffectiveRates(rIn: baseIn, rCr: baseCr, rCw: baseCw, rCw5m: baseCw5m, rCw1h: baseCw1h, rOut: baseOut)
        }

        let rIn = tier.input ?? baseIn
        let rOut = tier.output ?? baseOut
        let inRatio = baseIn > 0 ? (rIn / baseIn) : 1.0
        let rCr = tier.cr ?? (baseCr * inRatio)
        let rCw = tier.cw ?? tier.cw5m ?? (baseCw * inRatio)
        let rCw5m: Double
        let rCw1h: Double
        if isAnthropic {
            rCw5m = tier.cw5m ?? tier.cw ?? (baseCw5m * inRatio)
            rCw1h = tier.cw1h ?? (baseCw1h * inRatio)
        } else {
            rCw5m = rCw
            rCw1h = rCw
        }
        return EffectiveRates(rIn: rIn, rCr: rCr, rCw: rCw, rCw5m: rCw5m, rCw1h: rCw1h, rOut: rOut)
    }

    static func dayBounds(days: Int, now: Date = Date(), calendar: Calendar = .current) -> (start: Date, dates: [String], bounds: [Double]) {
        let start = localWindowStart(days: days, now: now, calendar: calendar)
        var dates: [String] = []
        dates.reserveCapacity(days)
        var bounds: [Double] = []
        bounds.reserveCapacity(days + 1)
        for i in 0...days {
            let d = calendar.date(byAdding: .day, value: i, to: start) ?? start.addingTimeInterval(Double(i) * 86_400)
            bounds.append(d.timeIntervalSince1970)
            if i < days {
                dates.append(formatLocalYMD(d, calendar: calendar))
            }
        }
        return (start, dates, bounds)
    }

    static func dayIndex(for ts: Double, bounds: [Double], days: Int) -> Int? {
        var lo = 0
        var hi = bounds.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if bounds[mid] <= ts {
                lo = mid + 1
            } else {
                hi = mid
            }
        }
        let idx = lo - 1
        return (idx >= 0 && idx < days) ? idx : nil
    }

    static func priceUsageRecords(
        days: Int,
        records: [UsageEventRecord]?,
        catalog: [String: PricingEntry],
        userCfg: UserPricingConfig,
        isAnthropic: Bool = false,
        now: Date = Date()
    ) -> ApiCost? {
        guard let records else { return nil }
        let (_, dates, bounds) = dayBounds(days: days, now: now)
        let startBound = bounds[0]
        let endBound = min(now.timeIntervalSince1970, bounds[days])
        var dailyUsd = Array(repeating: 0.0, count: days)

        struct ModelAcc {
            var usd: Double = 0.0
            var reqs: Int = 0
            var inTok: Int = 0
            var outTok: Int = 0
            var crTok: Int = 0
        }
        struct UnpricedAcc {
            var reqs: Int = 0
            var tokens: Int = 0
        }

        var perModel: [String: ModelAcc] = [:]
        var unpriced: [String: UnpricedAcc] = [:]
        var totalReqs = 0
        var totalInTok = 0
        var totalOutTok = 0
        var totalCrTok = 0
        var resolveCache: [String: ResolvedModel] = [:]

        for rec in records {
            if rec.ts < startBound || rec.ts > endBound { continue }
            guard let dIdx = dayIndex(for: rec.ts, bounds: bounds, days: days) else { continue }
            let resolved: ResolvedModel
            if let cached = resolveCache[rec.model] {
                resolved = cached
            } else {
                let r = resolveModel(rec.model, catalog: catalog, userCfg: userCfg)
                resolveCache[rec.model] = r
                resolved = r
            }
            if resolved.status == .ignored { continue }

            let pTok = max(0, rec.promptTokens)
            let nInp = max(0, rec.inp)
            let nCr = max(0, rec.cr)
            let nCw = max(0, rec.cw)
            let nCw5m = max(0, rec.cw5m)
            let nCw1h = max(0, rec.cw1h)
            let nOut = max(0, rec.out)
            let recIn = nInp + nCr + nCw + nCw5m + nCw1h
            totalReqs += 1
            totalInTok += recIn
            totalOutTok += nOut
            totalCrTok += nCr

            guard let key = resolved.key else { continue }
            if resolved.status == .unpriced {
                var u = unpriced[key] ?? UnpricedAcc()
                u.reqs += 1
                u.tokens += recIn + nOut
                unpriced[key] = u
                continue
            }
            guard let entry = resolved.entry else { continue }
            let entryIsAnth = isAnthropic || entry.provider == "anthropic"
            let rates = effectiveRatesForRequest(entry: entry, promptTokens: pTok, isAnthropic: entryIsAnth)
            let usd = (
                Double(nInp) * rates.rIn
                + Double(nCr) * rates.rCr
                + Double(nCw) * rates.rCw
                + Double(nCw5m) * rates.rCw5m
                + Double(nCw1h) * rates.rCw1h
                + Double(nOut) * rates.rOut
            ) / 1_000_000.0

            dailyUsd[dIdx] += usd
            var acc = perModel[key] ?? ModelAcc()
            acc.usd += usd
            acc.reqs += 1
            acc.inTok += recIn
            acc.outTok += nOut
            acc.crTok += nCr
            perModel[key] = acc
        }

        var models: [ModelCost] = []
        var totalUsd = 0.0
        for (model, stats) in perModel.sorted(by: { $0.value.usd > $1.value.usd }) {
            if stats.inTok + stats.outTok == 0 && !(catalog[model]?.free ?? false) { continue }
            totalUsd += stats.usd
            let hitPct = stats.inTok > 0
                ? roundHalfToEven(100.0 * Double(stats.crTok) / Double(stats.inTok), places: 1)
                : nil
            models.append(ModelCost(
                model: model,
                usd: roundHalfToEven(stats.usd, places: 2),
                requests: stats.reqs,
                tokens: stats.inTok + stats.outTok,
                cacheHitPct: hitPct
            ))
        }

        let unpricedList = unpriced
            .sorted { ($0.value.tokens != $1.value.tokens) ? ($0.value.tokens > $1.value.tokens) : ($0.key < $1.key) }
            .map { UnpricedModel(model: $0.key, requests: $0.value.reqs, tokens: $0.value.tokens, status: "unknown") }

        let toolHitPct = totalInTok > 0
            ? roundHalfToEven(100.0 * Double(totalCrTok) / Double(totalInTok), places: 1)
            : nil

        return ApiCost(
            days: days,
            usd: roundHalfToEven(totalUsd, places: 2),
            requests: totalReqs,
            tokens: totalInTok + totalOutTok,
            inputTokens: totalInTok,
            cacheReadTokens: totalCrTok,
            cacheHitPct: toolHitPct,
            dates: dates,
            dailyUsd: dailyUsd.map { roundHalfToEven($0, places: 2) },
            models: models,
            unpriced: unpricedList
        )
    }
}

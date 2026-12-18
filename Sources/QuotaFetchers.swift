import Darwin
import Foundation
import os

// MARK: - Errors & Constants

enum QuotaFetchError: Error, LocalizedError {
    case notInstalled(String)
    case notLoggedIn(String)
    case timeout(Int)
    case runtime(String)

    var errorDescription: String? {
        switch self {
        case .notInstalled(let tool): "\(tool) not found"
        case .notLoggedIn(let msg): msg.isEmpty ? "not logged in" : msg
        case .timeout(let secs): "timed out after \(secs)s"
        case .runtime(let msg): msg
        }
    }
}

private let cliTimeoutSecs = 45
private let resetWarnDaysDefault = 3
private let defaultCostDays = 7

private let codexRequestsBytes = Array("""
{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"clientInfo":{"name":"ai-usage","version":"0.1"}}}
{"jsonrpc":"2.0","method":"initialized"}
{"jsonrpc":"2.0","id":2,"method":"account/rateLimits/read"}

""".utf8)

private let claudeStopPrefixes = ["what's contributing", "usage breakdown", "last 24h", "last 7d"]

private let codexPlans: [String: String] = [
    "free": "Free",
    "go": "Go",
    "plus": "Plus",
    "pro": "Pro",
    "prolite": "Pro Lite",
    "promax": "Pro Max",
    "team": "Team",
    "business": "Business",
    "self_serve_business_prolite": "Business Pro Lite",
    "self_serve_business_usage_based": "Business",
    "enterprise": "Enterprise",
    "ent26": "Enterprise",
    "enterprise_cbp_automation": "Enterprise",
    "enterprise_cbp_usage_based": "Enterprise",
    "edu": "Edu",
    "edu_plus": "Edu Plus",
    "edu_pro": "Edu Pro",
    "sci": "Sci",
    "sci_plus": "Sci Plus",
]

private let claudePlans: [String: String] = [
    "free": "Free",
    "pro": "Pro",
    "max": "Max",
    "max_5x": "Max 5x",
    "max_20x": "Max 20x",
    "team": "Team",
    "enterprise": "Enterprise",
]

private let ansiEscapeRegex = try! NSRegularExpression(
    pattern: #"\x1b\[[0-?]*[ -/]*[@-~]|\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)"#
)
private let segmentSplitRegex = try! NSRegularExpression(pattern: #"[·•|;]"#)
private let pctPartRegex = try! NSRegularExpression(
    pattern: #"^(\d+(?:\.\d+)?)\s*%\s*(used|left|remaining)\b"#,
    options: [.caseInsensitive]
)
private let relTokenRegex = try! NSRegularExpression(
    pattern: #"(\d+)\s*(d(?:ays?)?|h(?:(?:ou)?rs?)?|m(?:in(?:ute)?s?)?|s(?:ec(?:ond)?s?)?)\b"#,
    options: [.caseInsensitive]
)
private let thirdPartyGroupRegex = try! NSRegularExpression(
    pattern: #"\b(?:claude|gpt)\b"#,
    options: [.caseInsensitive]
)
private let notLoggedInRegex = try! NSRegularExpression(
    pattern: #"\b(?:not logged in|not signed in|not authenticated|unauthenticated|login required|sign in required|please (?:log ?in|sign in)|authentication required|no credentials|not subscribed|chatgpt auth(?:entication)? required|only available for chatgpt|no active subscription|run `/login`)\b"#,
    options: [.caseInsensitive]
)
private let planMultiplierRegex = try! NSRegularExpression(pattern: #"^\d+x$"#)
private let claudePlanPrefixRegex = try! NSRegularExpression(
    pattern: #"^(?:default_)?claude_"#,
    options: [.caseInsensitive]
)

// MARK: - Process-Group Safe Subprocess Runner (posix_spawn + poll)

struct CommandOutput: Sendable {
    let returnCode: Int32
    let stdout: String
    let stderr: String
}

enum PosixSubprocess {
    private static func makeCStringArray(_ strings: [String]) -> [UnsafeMutablePointer<CChar>?] {
        var result = strings.map { strdup($0) }
        result.append(nil)
        return result
    }

    private static func freeCStringArray(_ array: inout [UnsafeMutablePointer<CChar>?]) {
        for ptr in array {
            if let ptr { free(ptr) }
        }
        array.removeAll()
    }

    private static func killGroupAndReap(pid: pid_t, graceSecs: Double = 1.0, alreadyReapedStatus: Int32? = nil) -> Int32 {
        var reapedStatus = alreadyReapedStatus
        var status: Int32 = 0
        if reapedStatus == nil && waitpid(pid, &status, WNOHANG) == pid {
            reapedStatus = decodeStatus(status)
        }
        // Always signal the process group so lingering grandchildren cannot leak even if the leader already exited.
        _ = kill(-pid, SIGTERM)
        if reapedStatus == nil {
            _ = kill(pid, SIGTERM)
            let deadline = Date().addingTimeInterval(graceSecs)
            while Date() < deadline {
                if waitpid(pid, &status, WNOHANG) == pid {
                    reapedStatus = decodeStatus(status)
                    break
                }
                usleep(20_000)
            }
        } else if graceSecs > 0 {
            usleep(UInt32(min(0.2, graceSecs) * 1_000_000))
        }
        _ = kill(-pid, SIGKILL)
        if reapedStatus == nil {
            _ = kill(pid, SIGKILL)
            while waitpid(pid, &status, 0) < 0 && errno == EINTR {}
            reapedStatus = decodeStatus(status)
        }
        return reapedStatus ?? -1
    }

    private static func decodeStatus(_ status: Int32) -> Int32 {
        let low = status & 0x7f
        if low == 0 {
            return (status >> 8) & 0xff
        }
        return -low
    }

    private static func spawn(
        executable: String,
        arguments: [String],
        environment: [String: String],
        pipeStdin: Bool,
        captureStderr: Bool
    ) throws -> (pid: pid_t, stdinFd: Int32, stdoutFd: Int32, stderrFd: Int32) {
        var inPipe: [Int32] = [-1, -1]
        var outPipe: [Int32] = [-1, -1]
        var errPipe: [Int32] = [-1, -1]

        func closeAll() {
            for fd in inPipe + outPipe + errPipe where fd >= 0 {
                close(fd)
            }
        }

        if pipeStdin && pipe(&inPipe) != 0 {
            throw QuotaFetchError.runtime("pipe(stdin) failed")
        }
        if pipe(&outPipe) != 0 {
            closeAll()
            throw QuotaFetchError.runtime("pipe(stdout) failed")
        }
        if captureStderr && pipe(&errPipe) != 0 {
            closeAll()
            throw QuotaFetchError.runtime("pipe(stderr) failed")
        }

        var actions: posix_spawn_file_actions_t? = nil
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }

        if pipeStdin {
            posix_spawn_file_actions_adddup2(&actions, inPipe[0], STDIN_FILENO)
            posix_spawn_file_actions_addclose(&actions, inPipe[0])
            posix_spawn_file_actions_addclose(&actions, inPipe[1])
        } else {
            posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
        }

        posix_spawn_file_actions_adddup2(&actions, outPipe[1], STDOUT_FILENO)
        posix_spawn_file_actions_addclose(&actions, outPipe[0])
        posix_spawn_file_actions_addclose(&actions, outPipe[1])

        if captureStderr {
            posix_spawn_file_actions_adddup2(&actions, errPipe[1], STDERR_FILENO)
            posix_spawn_file_actions_addclose(&actions, errPipe[0])
            posix_spawn_file_actions_addclose(&actions, errPipe[1])
        } else {
            posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0)
        }

        var attr: posix_spawnattr_t? = nil
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }
        // Isolate process group AND close all non-file-action FDs (prevents cross-tool pipe & lock inheritance).
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT))
        posix_spawnattr_setpgroup(&attr, 0)

        var argv = makeCStringArray([executable] + arguments)
        var envp = makeCStringArray(environment.map { "\($0.key)=\($0.value)" })
        defer {
            freeCStringArray(&argv)
            freeCStringArray(&envp)
        }

        var pid: pid_t = 0
        let rc = posix_spawn(&pid, executable, &actions, &attr, &argv, &envp)
        if rc != 0 {
            closeAll()
            throw QuotaFetchError.runtime("spawn failed: \(String(cString: strerror(rc)))")
        }

        if pipeStdin { close(inPipe[0]) }
        close(outPipe[1])
        if captureStderr { close(errPipe[1]) }

        return (pid, pipeStdin ? inPipe[1] : -1, outPipe[0], captureStderr ? errPipe[0] : -1)
    }

    static func runRaw(
        executable: String,
        arguments: [String],
        environment: [String: String],
        timeoutSecs: Double,
        captureStderr: Bool = true
    ) throws -> (returnCode: Int32, stdout: Data, stderr: Data) {
        let spawned = try spawn(
            executable: executable,
            arguments: arguments,
            environment: environment,
            pipeStdin: false,
            captureStderr: captureStderr
        )
        let pid = spawned.pid
        var outFd = spawned.stdoutFd
        var errFd = spawned.stderrFd

        defer {
            if outFd >= 0 { close(outFd) }
            if errFd >= 0 { close(errFd) }
        }

        let deadline = Date().addingTimeInterval(timeoutSecs)
        var outData = Data()
        var errData = Data()
        var buf = [UInt8](repeating: 0, count: 65536)
        var exitedStatus: Int32? = nil
        var postExitDeadline: Date? = nil

        while outFd >= 0 || errFd >= 0 {
            // Check whether leader exited so a lingering grandchild holding stdout/stderr open can't stall us for 45s.
            if exitedStatus == nil {
                var st: Int32 = 0
                if waitpid(pid, &st, WNOHANG) == pid {
                    exitedStatus = decodeStatus(st)
                    postExitDeadline = Date().addingTimeInterval(0.5)
                }
            }

            let now = Date()
            if let postDeadline = postExitDeadline, now >= postDeadline {
                break
            }
            let remaining = deadline.timeIntervalSince(now)
            if remaining <= 0 {
                _ = killGroupAndReap(pid: pid, graceSecs: 0.2, alreadyReapedStatus: exitedStatus)
                throw QuotaFetchError.timeout(Int(ceil(timeoutSecs)))
            }

            var pfds: [pollfd] = []
            if outFd >= 0 { pfds.append(pollfd(fd: outFd, events: Int16(POLLIN), revents: 0)) }
            if errFd >= 0 { pfds.append(pollfd(fd: errFd, events: Int16(POLLIN), revents: 0)) }

            let effectiveRemaining = postExitDeadline.map { min(remaining, max(0.01, $0.timeIntervalSince(now))) } ?? remaining
            let timeoutMs = Int32(min(200.0, max(10.0, effectiveRemaining * 1000.0)))
            let ready = pfds.withUnsafeMutableBufferPointer { poll($0.baseAddress, nfds_t($0.count), timeoutMs) }
            if ready < 0 {
                if errno == EINTR { continue }
                break
            }
            if ready == 0 { continue }

            for p in pfds {
                if (p.revents & Int16(POLLIN | POLLHUP | POLLERR)) != 0 {
                    let n = Darwin.read(p.fd, &buf, buf.count)
                    if n > 0 {
                        if p.fd == outFd {
                            outData.append(buf, count: n)
                        } else {
                            errData.append(buf, count: n)
                        }
                    } else if n == 0 || (n < 0 && errno != EINTR && errno != EAGAIN) {
                        close(p.fd)
                        if p.fd == outFd { outFd = -1 } else { errFd = -1 }
                    }
                }
            }
        }

        if let code = exitedStatus {
            _ = killGroupAndReap(pid: pid, graceSecs: 0.05, alreadyReapedStatus: code)
            return (code, outData, errData)
        }

        var status: Int32 = 0
        while true {
            let w = waitpid(pid, &status, WNOHANG)
            if w == pid {
                let code = decodeStatus(status)
                _ = killGroupAndReap(pid: pid, graceSecs: 0.05, alreadyReapedStatus: code)
                return (code, outData, errData)
            }
            if w < 0 && errno != EINTR {
                _ = killGroupAndReap(pid: pid, graceSecs: 0.05, alreadyReapedStatus: -1)
                return (-1, outData, errData)
            }
            if Date() >= deadline {
                _ = killGroupAndReap(pid: pid, graceSecs: 0.2)
                throw QuotaFetchError.timeout(Int(ceil(timeoutSecs)))
            }
            usleep(20_000)
        }
    }

    static func run(
        executable: String,
        arguments: [String],
        timeoutSecs: Int = cliTimeoutSecs,
        captureStderr: Bool = true
    ) throws -> CommandOutput {
        let env = RuntimeEnvironment.resolved().environment
        let res = try runRaw(
            executable: executable,
            arguments: arguments,
            environment: env,
            timeoutSecs: Double(timeoutSecs),
            captureStderr: captureStderr
        )
        return CommandOutput(
            returnCode: res.returnCode,
            stdout: String(decoding: res.stdout, as: UTF8.self),
            stderr: String(decoding: res.stderr, as: UTF8.self)
        )
    }

    static func runCodexAppServer(executable: String, timeoutSecs: Int = cliTimeoutSecs) throws -> [String: Any] {
        let env = RuntimeEnvironment.resolved().environment
        let spawned = try spawn(
            executable: executable,
            arguments: ["app-server"],
            environment: env,
            pipeStdin: true,
            captureStderr: false
        )
        let pid = spawned.pid
        var stdinFd = spawned.stdinFd
        let stdoutFd = spawned.stdoutFd

        defer {
            if stdinFd >= 0 { close(stdinFd) }
            close(stdoutFd)
            _ = killGroupAndReap(pid: pid, graceSecs: 1.0)
        }

        // Write the 3 JSON-RPC requests.
        var written = 0
        while written < codexRequestsBytes.count {
            let n = codexRequestsBytes.withUnsafeBytes { ptr in
                Darwin.write(stdinFd, ptr.baseAddress!.advanced(by: written), codexRequestsBytes.count - written)
            }
            if n < 0 {
                if errno == EINTR { continue }
                throw QuotaFetchError.runtime("failed writing to codex app-server")
            }
            written += n
        }

        let deadline = Date().addingTimeInterval(TimeInterval(timeoutSecs))
        var pending = Data()
        var buf = [UInt8](repeating: 0, count: 65536)

        while true {
            let remaining = deadline.timeIntervalSinceNow
            if remaining <= 0 {
                throw QuotaFetchError.timeout(timeoutSecs)
            }
            var pfd = pollfd(fd: stdoutFd, events: Int16(POLLIN), revents: 0)
            let timeoutMs = Int32(min(1000.0, max(10.0, remaining * 1000.0)))
            let ready = poll(&pfd, 1, timeoutMs)
            if ready < 0 {
                if errno == EINTR { continue }
                throw QuotaFetchError.runtime("poll failed on codex app-server")
            }
            if ready == 0 { continue }

            let n = Darwin.read(stdoutFd, &buf, buf.count)
            if n < 0 {
                if errno == EINTR { continue }
                throw QuotaFetchError.runtime("read failed on codex app-server")
            }
            if n == 0 {
                throw QuotaFetchError.runtime("app-server closed stdout before replying")
            }

            pending.append(buf, count: n)
            while let nlIdx = pending.firstIndex(of: 0x0A) {
                let lineData = pending[..<nlIdx]
                pending.removeSubrange(...nlIdx)
                if let obj = (try? JSONSerialization.jsonObject(with: Data(lineData))) as? [String: Any],
                   let idVal = jsonStrictInt(obj["id"]), idVal == 2 {
                    if stdinFd >= 0 {
                        close(stdinFd)
                        stdinFd = -1
                    }
                    return obj
                }
            }
        }
    }
}

// MARK: - Shared Parsing Helpers

private func stripANSI(_ text: String) -> String {
    guard text.contains("\u{1b}") else { return text }
    let range = NSRange(text.startIndex..<text.endIndex, in: text)
    return ansiEscapeRegex.stringByReplacingMatches(in: text, range: range, withTemplate: "")
}

private func asNumber(_ value: Any?) -> Double? {
    if let d = jsonDouble(value) { return d }
    if let s = value as? String {
        let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 32, let d = Double(trimmed), d.isFinite else { return nil }
        return d
    }
    return nil
}

private func clampPct(_ value: Double) -> Int {
    max(0, min(100, Int(value.rounded(.toNearestOrEven))))
}

private func parseTimestamp(_ value: Any?) -> Date? {
    if value == nil || value is NSNull || isJSONBool(value) { return nil }
    if let num = jsonDouble(value) {
        guard num > 0 else { return nil }
        let epoch = num > 1e12 ? (num / 1000.0) : num
        guard epoch < 4_102_444_800 else { return nil } // sane upper bound (< 2100)
        return Date(timeIntervalSince1970: epoch)
    }
    if let str = value as? String {
        let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let ts = parseISOUTCTimestamp(trimmed), ts > 0 else { return nil }
        return Date(timeIntervalSince1970: ts)
    }
    return nil
}

private func splitTrailingParens(_ text: String) -> (base: String, inside: String?) {
    guard text.hasSuffix(")"), let openIdx = text.lastIndex(of: "("), openIdx > text.startIndex else {
        return (text, nil)
    }
    let innerStart = text.index(after: openIdx)
    let innerEnd = text.index(before: text.endIndex)
    let inside = text[innerStart..<innerEnd].trimmingCharacters(in: .whitespacesAndNewlines)
    if !inside.isEmpty && !inside.contains("(") && !inside.contains(")") {
        let base = text[..<openIdx].trimmingCharacters(in: .whitespacesAndNewlines)
        return (base, inside)
    }
    return (text, nil)
}

private func formatPlan(_ raw: Any?, known: [String: String]) -> String? {
    guard let s = raw as? String else { return nil }
    let key = s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard !key.isEmpty, key != "none", key != "unknown" else { return nil }
    if let mapped = known[key] { return mapped }
    let parts = key.split(whereSeparator: { $0 == "_" || $0 == "-" }).map(String.init).filter { !$0.isEmpty }
    return parts.map { part in
        let r = NSRange(part.startIndex..<part.endIndex, in: part)
        if planMultiplierRegex.firstMatch(in: part, range: r) != nil {
            return part
        }
        return part.prefix(1).uppercased() + part.dropFirst()
    }.joined(separator: " ")
}

private func matchesNotLoggedIn(_ text: String) -> Bool {
    let r = NSRange(text.startIndex..<text.endIndex, in: text)
    return notLoggedInRegex.firstMatch(in: text, range: r) != nil
}

private func sanitizeError(_ raw: String) -> String {
    let collapsed = raw.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    return String(collapsed.prefix(120))
}

// MARK: - Codex Fetcher

enum CodexFetcher {
    static func fetchResult(executable: String) throws -> [String: Any] {
        let response = try PosixSubprocess.runCodexAppServer(executable: executable)
        if let errObj = response["error"] {
            let msg: String
            if let dict = errObj as? [String: Any], let m = dict["message"] as? String, !m.isEmpty {
                msg = m
            } else {
                msg = String(describing: errObj)
            }
            throw QuotaFetchError.runtime(msg.isEmpty ? "app-server returned an error" : msg)
        }
        guard let result = response["result"] as? [String: Any] else {
            throw QuotaFetchError.runtime("app-server returned missing result")
        }
        return result
    }

    static func parsePlan(_ result: [String: Any]) -> String? {
        var candidates: [Any?] = []
        if let primary = result["rateLimits"] as? [String: Any] {
            candidates.append(primary["planType"])
        }
        if let byId = result["rateLimitsByLimitId"] as? [String: Any] {
            for val in byId.values {
                if let limit = val as? [String: Any] {
                    candidates.append(limit["planType"])
                }
            }
        }
        for raw in candidates {
            if let plan = formatPlan(raw, known: codexPlans) {
                return plan
            }
        }
        return nil
    }

    static func parseWindows(_ result: [String: Any]) -> [UsageWindow] {
        var limits: [(String, [String: Any])] = []
        if let byId = result["rateLimitsByLimitId"] as? [String: Any], !byId.isEmpty {
            for key in byId.keys.sorted() {
                if let dict = byId[key] as? [String: Any] {
                    limits.append((key, dict))
                }
            }
        } else if let primary = result["rateLimits"] as? [String: Any] {
            limits.append(("codex", primary))
        }

        var windows: [UsageWindow] = []
        for (limitID, limit) in limits {
            let prefix = (limit["limitName"] as? String)
                ?? (limit["limitId"] as? String)
                ?? limitID

            var candidates: [[String: Any]] = []
            if let p = limit["primary"] as? [String: Any] { candidates.append(p) }
            if let s = limit["secondary"] as? [String: Any] { candidates.append(s) }
            if candidates.isEmpty, let list = limit["windows"] as? [Any] {
                candidates = list.compactMap { $0 as? [String: Any] }
            }

            for win in candidates {
                var used = asNumber(win["usedPercent"]) ?? asNumber(win["used_percent"])
                if used == nil {
                    if let rem = asNumber(win["remainingPercent"]) ?? asNumber(win["remaining_percent"]) {
                        used = 100.0 - rem
                    }
                }
                guard let usedVal = used else { continue }

                let minutes = asNumber(win["windowDurationMins"]) ?? asNumber(win["window_duration_mins"])
                var label: String
                if let mins = minutes {
                    let minsInt = Int(mins.rounded(.toNearestOrEven))
                    switch minsInt {
                    case 300: label = "5h"
                    case 10080: label = "weekly"
                    default: label = "\(minsInt)m"
                    }
                } else {
                    label = (win["label"] as? String) ?? (win["name"] as? String) ?? "limit"
                }
                if limits.count > 1 {
                    label = "\(prefix) \(label)"
                }
                let rawReset = win["resetsAt"] ?? win["resets_at"]
                windows.append(UsageWindow(
                    label: label,
                    usedPct: clampPct(usedVal),
                    resetsAt: parseTimestamp(rawReset)
                ))
            }
        }
        return windows
    }

    static func parseResetCredits(_ result: [String: Any]) -> [ResetCredit] {
        guard let container = result["rateLimitResetCredits"] as? [String: Any],
              let rawCredits = container["credits"] as? [Any] else {
            return []
        }
        var credits: [ResetCredit] = []
        for item in rawCredits {
            guard let credit = item as? [String: Any],
                  (credit["status"] as? String) == "available" else {
                continue
            }
            let rawExp = credit["expiresAt"] ?? credit["expires_at"]
            let title = (credit["title"] as? String).flatMap({ $0.isEmpty ? nil : $0 }) ?? "Reset credit"
            credits.append(ResetCredit(title: title, expiresAt: parseTimestamp(rawExp)))
        }
        return credits.sorted { ($0.expiresAt ?? .distantFuture) < ($1.expiresAt ?? .distantFuture) }
    }
}

// MARK: - Claude Code Fetcher

enum ClaudeFetcher {
    private static func splitResetPart(_ part: String) -> (resetVal: String?, zone: String?) {
        let low = part.lowercased()
        var rest: String
        if low.hasPrefix("resets ") {
            rest = String(part.dropFirst(7)).trimmingCharacters(in: .whitespacesAndNewlines)
        } else if low.hasPrefix("reset ") {
            rest = String(part.dropFirst(6)).trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            return (nil, nil)
        }
        if rest.lowercased().hasPrefix("at ") {
            rest = String(rest.dropFirst(3)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let (resetVal, zone) = splitTrailingParens(rest)
        return (resetVal.isEmpty ? nil : resetVal, zone)
    }

    private static func normalizeLabel(_ header: String) -> String {
        let (base, qualifier) = splitTrailingParens(header.trimmingCharacters(in: .whitespacesAndNewlines))
        let baseClean = base.lowercased().hasPrefix("current ")
            ? String(base.dropFirst(8)).trimmingCharacters(in: .whitespacesAndNewlines)
            : base
        let low = baseClean.lowercased()
        if low == "session" || low == "5h" || low == "5-hour" || low == "5 hour"
            || low.hasPrefix("session ") || low.hasPrefix("5h ") || low.hasPrefix("5-hour ") || low.hasPrefix("5 hour ") {
            return qualifier.map { "session (\($0))" } ?? "session (5h)"
        }
        if low == "week" || low == "weekly" || low == "7d" || low == "7-day" || low == "7 day"
            || low.hasPrefix("week ") || low.hasPrefix("weekly ") || low.hasPrefix("7d ") || low.hasPrefix("7-day ") || low.hasPrefix("7 day ") {
            return qualifier.map { "weekly (\($0))" } ?? "weekly"
        }
        return qualifier.map { "\(baseClean) (\($0))" } ?? baseClean
    }

    static func parseReset(_ value: String?, zoneName: String?, now: Date = Date()) -> Date? {
        guard let value else { return nil }
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= 128 else { return nil }

        if let isoDate = parseISOUTCDate(text) {
            return isoDate
        }

        let tz: TimeZone
        if let zoneName {
            let trimmedZone = zoneName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let resolved = TimeZone(identifier: trimmedZone) else { return nil }
            tz = resolved
        } else {
            tz = TimeZone.current
        }

        // Relative duration: "in 4h 30m"
        if text.lowercased().hasPrefix("in ") {
            let tail = String(text.dropFirst(3))
            let nsTail = tail as NSString
            let matches = relTokenRegex.matches(in: tail, range: NSRange(location: 0, length: nsTail.length))
            guard !matches.isEmpty else { return nil }
            var deltaSeconds: Double = 0
            for m in matches {
                let numStr = nsTail.substring(with: m.range(at: 1))
                guard numStr.count <= 9, let amount = Double(numStr) else { return nil }
                let unit = nsTail.substring(with: m.range(at: 2)).lowercased().first
                switch unit {
                case "d": deltaSeconds += amount * 86_400
                case "h": deltaSeconds += amount * 3_600
                case "m": deltaSeconds += amount * 60
                case "s": deltaSeconds += amount
                default: break
                }
            }
            return now.addingTimeInterval(deltaSeconds)
        }

        var tokens = text.replacingOccurrences(of: ",", with: " ")
            .split(whereSeparator: \.isWhitespace)
            .map(String.init)
            .filter { $0.lowercased() != "at" }
        if let first = tokens.first, first.lowercased() == "on" {
            tokens.removeFirst()
        }
        if tokens.count >= 2, let last = tokens.last?.lowercased(), (last == "am" || last == "pm") {
            tokens[tokens.count - 2] += tokens.last!
            tokens.removeLast()
        }
        let norm = tokens.joined(separator: " ")
        guard !norm.isEmpty else { return nil }

        func parseWithFormats(_ input: String, formats: [String], timeZone: TimeZone) -> Date? {
            let df = DateFormatter()
            df.locale = Locale(identifier: "en_US_POSIX")
            df.timeZone = timeZone
            df.isLenient = false
            for fmt in formats {
                df.dateFormat = fmt
                if let d = df.date(from: input) {
                    return d
                }
            }
            return nil
        }

        // Full date + year
        let withYearFormats = [
            "MMM d yyyy h:mma", "MMM d yyyy ha", "MMM d yyyy H:mm",
            "MMMM d yyyy h:mma", "MMMM d yyyy ha", "MMMM d yyyy H:mm",
            "yyyy-MM-dd h:mma", "yyyy-MM-dd ha", "yyyy-MM-dd H:mm",
        ]
        if let parsed = parseWithFormats(norm, formats: withYearFormats, timeZone: tz) {
            return parsed
        }

        // Month + day without year (handle Feb 29 leap year properly)
        let noYearFormats = [
            "yyyy MMM d h:mma", "yyyy MMM d ha", "yyyy MMM d H:mm",
            "yyyy MMMM d h:mma", "yyyy MMMM d ha", "yyyy MMMM d H:mm",
        ]
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        if let refDate = parseWithFormats("2000 " + norm, formats: noYearFormats, timeZone: tz) {
            let parts = cal.dateComponents([.month, .day, .hour, .minute, .second], from: refDate)
            let cutoff = now.addingTimeInterval(-86_400)
            let firstYear = cal.component(.year, from: cutoff)
            for year in firstYear..<(firstYear + 9) {
                var comps = DateComponents()
                comps.year = year
                comps.month = parts.month
                comps.day = parts.day
                comps.hour = parts.hour
                comps.minute = parts.minute
                comps.second = parts.second
                comps.timeZone = tz
                if let candidate = cal.date(from: comps) {
                    let check = cal.dateComponents([.year, .month, .day], from: candidate)
                    if check.year == year && check.month == parts.month && check.day == parts.day && candidate >= cutoff {
                        return candidate
                    }
                }
            }
            return nil
        }

        // Time-only
        let timeOnlyFormats = ["h:mma", "ha", "H:mm"]
        if let parsedTime = parseWithFormats(norm, formats: timeOnlyFormats, timeZone: tz) {
            let tParts = cal.dateComponents([.hour, .minute, .second], from: parsedTime)
            var dParts = cal.dateComponents([.year, .month, .day], from: now)
            dParts.hour = tParts.hour
            dParts.minute = tParts.minute
            dParts.second = tParts.second
            dParts.timeZone = tz
            if let candidate = cal.date(from: dParts) {
                if candidate < now.addingTimeInterval(-300) {
                    return cal.date(byAdding: .day, value: 1, to: candidate)
                }
                return candidate
            }
        }
        return nil
    }

    static func parseUsageText(_ text: String, now: Date = Date()) -> [UsageWindow] {
        let clean = stripANSI(text)
        var windows: [UsageWindow] = []

        for rawLine in clean.split(whereSeparator: \.isNewline) {
            let stripped = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !stripped.isEmpty else { continue }
            let low = stripped.lowercased()
            if claudeStopPrefixes.contains(where: { low.hasPrefix($0) }) {
                break
            }
            guard let colonIdx = stripped.firstIndex(of: ":") else { continue }
            let header = stripped[..<colonIdx].trimmingCharacters(in: .whitespacesAndNewlines)
            let body = stripped[stripped.index(after: colonIdx)...].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !header.isEmpty, !body.isEmpty else { continue }

            // Split body by segment separators [·•|;]
            let nsBody = body as NSString
            let matches = segmentSplitRegex.matches(in: body, range: NSRange(location: 0, length: nsBody.length))
            var parts: [String] = []
            var cursor = 0
            for m in matches {
                let seg = nsBody.substring(with: NSRange(location: cursor, length: m.range.location - cursor))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !seg.isEmpty { parts.append(seg) }
                cursor = m.range.location + m.range.length
            }
            let lastSeg = nsBody.substring(from: cursor).trimmingCharacters(in: .whitespacesAndNewlines)
            if !lastSeg.isEmpty { parts.append(lastSeg) }

            var usedPct: Int? = nil
            var pctIdx: Int? = nil
            for (idx, part) in parts.enumerated() {
                let nsPart = part as NSString
                if let m = pctPartRegex.firstMatch(in: part, range: NSRange(location: 0, length: nsPart.length)) {
                    let numStr = nsPart.substring(with: m.range(at: 1))
                    let kind = nsPart.substring(with: m.range(at: 2)).lowercased()
                    if let val = asNumber(numStr) {
                        usedPct = clampPct(kind == "used" ? val : (100.0 - val))
                        pctIdx = idx
                        break
                    }
                }
            }
            guard let pct = usedPct else { continue }

            var resetVal: String? = nil
            var zone: String? = nil
            for (idx, part) in parts.enumerated() where idx != pctIdx {
                let split = splitResetPart(part)
                if split.resetVal != nil {
                    resetVal = split.resetVal
                    zone = split.zone
                    break
                }
            }

            let resetsAt = parseReset(resetVal, zoneName: zone, now: now)
            windows.append(UsageWindow(
                label: normalizeLabel(header),
                usedPct: pct,
                resetsAt: resetsAt
            ))
        }
        return windows
    }

    static func authInfo(executable: String) -> (loggedIn: Bool?, plan: String?) {
        guard let output = try? PosixSubprocess.run(
            executable: executable,
            arguments: ["auth", "status"],
            timeoutSecs: min(cliTimeoutSecs, 10),
            captureStderr: false
        ) else {
            return (nil, nil)
        }
        let trimmed = output.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let data = trimmed.data(using: .utf8),
              let status = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return (nil, nil)
        }
        guard let loggedIn = jsonBool(status["loggedIn"]) else {
            return (nil, nil)
        }
        if !loggedIn {
            return (false, nil)
        }
        for key in ["planTier", "subscriptionType"] {
            if let raw = status[key] as? String {
                let trimmedRaw = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                let cleaned = claudePlanPrefixRegex.stringByReplacingMatches(
                    in: trimmedRaw,
                    range: NSRange(trimmedRaw.startIndex..<trimmedRaw.endIndex, in: trimmedRaw),
                    withTemplate: ""
                )
                if let plan = formatPlan(cleaned, known: claudePlans) {
                    return (true, plan)
                }
            }
        }
        return (true, nil)
    }

    static func fetchWindows(executable: String) throws -> [UsageWindow] {
        let commands: [[String]] = [
            ["-p", "/usage", "--output-format", "json", "--no-session-persistence"],
            ["-p", "/usage", "--no-session-persistence"],
        ]
        var lastError: Error? = nil

        for args in commands {
            let result = try PosixSubprocess.run(executable: executable, arguments: args)
            var text = result.stdout
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("{"),
               let data = trimmed.data(using: .utf8),
               let payload = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
                if jsonBool(payload["is_error"]) == true {
                    let err = (payload["result"] as? String)
                        ?? (payload["error"] as? String)
                        ?? "claude returned an error"
                    throw QuotaFetchError.runtime(err)
                }
                if let resText = payload["result"] as? String {
                    text = resText
                }
            }
            let windows = parseUsageText(text)
            if result.returnCode == 0 && !windows.isEmpty {
                return windows
            }
            let defaultMsg = result.returnCode != 0 ? "exited with status \(result.returnCode)" : "empty output"
            let errSource = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? result.stderr : text
            let firstLine = stripANSI(errSource)
                .split(whereSeparator: \.isNewline)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first { !$0.isEmpty } ?? defaultMsg
            lastError = QuotaFetchError.runtime(firstLine)
        }
        throw lastError ?? QuotaFetchError.runtime("empty output")
    }
}

// MARK: - Antigravity Fetcher

enum AgyFetcher {
    private static func groupName(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.lowercased().hasSuffix(" models") {
            return String(trimmed.dropLast(7)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return trimmed
    }

    private static func isThirdParty(_ name: String) -> Bool {
        let r = NSRange(name.startIndex..<name.endIndex, in: name)
        return thirdPartyGroupRegex.firstMatch(in: name, range: r) != nil
    }

    private static func bucketWindowName(_ bucket: [String: Any]) -> String {
        if let win = bucket["window"] as? String {
            let t = win.trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty { return t }
        }
        let hint = "\(bucket["id"] ?? "") \(bucket["name"] ?? "")".lowercased()
        if hint.contains("5h") || hint.contains("five hour") || hint.contains("5-hour") {
            return "5h"
        }
        if hint.contains("week") || hint.contains("7d") {
            return "weekly"
        }
        let fallback = (bucket["name"] as? String) ?? (bucket["id"] as? String) ?? "limit"
        return fallback.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func bucketUsedPct(_ bucket: [String: Any]) -> Int? {
        if let remFrac = asNumber(bucket["remaining_fraction"]) {
            return clampPct((1.0 - remFrac) * 100.0)
        }
        if let usedFrac = asNumber(bucket["used_fraction"]) {
            return clampPct(usedFrac * 100.0)
        }
        for key in ["remaining_percent", "remaining_pct"] {
            if let remPct = asNumber(bucket[key]) {
                return clampPct(100.0 - remPct)
            }
        }
        for key in ["used_percent", "used_pct"] {
            if let usedPct = asNumber(bucket[key]) {
                return clampPct(usedPct)
            }
        }
        return nil
    }

    static func parseReport(_ report: [String: Any]) throws -> [UsageWindow] {
        if let status = report["status"] as? String, status.uppercased() != "SUCCESS" {
            let msg = (report["message"] as? String) ?? (report["error"] as? String) ?? status
            throw QuotaFetchError.runtime(msg)
        }

        var groups: [Any]? = nil
        if let cmd = report["command"] as? [String: Any],
           let data = cmd["data"] as? [String: Any] {
            groups = data["groups"] as? [Any]
        }
        if groups == nil, let data = report["data"] as? [String: Any] {
            groups = data["groups"] as? [Any]
        }
        if groups == nil {
            groups = report["groups"] as? [Any]
        }

        var windows: [UsageWindow] = []
        if let groups {
            for gObj in groups {
                guard let group = gObj as? [String: Any] else { continue }
                let name = groupName((group["name"] as? String) ?? "")
                guard !name.isEmpty, !isThirdParty(name),
                      let buckets = group["buckets"] as? [Any] else {
                    continue
                }
                var parsedBuckets: [(isNot5h: Bool, window: UsageWindow)] = []
                for bObj in buckets {
                    guard let bucket = bObj as? [String: Any] else { continue }
                    if let bid = bucket["id"] as? String, bid.hasPrefix("3p-") { continue }
                    guard let usedPct = bucketUsedPct(bucket) else { continue }
                    let winName = bucketWindowName(bucket)
                    let rawReset = bucket["reset_time"] ?? bucket["resets_at"]
                    parsedBuckets.append((
                        winName != "5h",
                        UsageWindow(label: "\(name) \(winName)", usedPct: usedPct, resetsAt: parseTimestamp(rawReset))
                    ))
                }
                // Stable sort placing 5h before other windows
                let fiveH = parsedBuckets.filter { !$0.isNot5h }.map(\.window)
                let others = parsedBuckets.filter { $0.isNot5h }.map(\.window)
                windows.append(contentsOf: fiveH)
                windows.append(contentsOf: others)
            }
        }

        if !windows.isEmpty {
            return windows
        }

        // TSV fallback from "response" field
        if let response = report["response"] as? String {
            var fiveH: [UsageWindow] = []
            var others: [UsageWindow] = []
            for rawLine in stripANSI(response).split(whereSeparator: \.isNewline) {
                let cols = rawLine.split(separator: "\t", omittingEmptySubsequences: false)
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                guard cols.count >= 3 else { continue }
                let name = groupName(cols[0])
                guard !name.isEmpty, !isThirdParty(name) else { continue }
                let bucketLabel = cols[1]
                let pctStr = cols[2].replacingOccurrences(of: "%", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard let pctNum = asNumber(pctStr) else { continue }
                let lowBucket = bucketLabel.lowercased()
                let isRemaining = lowBucket.contains("remaining") || lowBucket.contains("left")
                let usedPct = clampPct(isRemaining ? (100.0 - pctNum) : pctNum)
                let winName: String
                if lowBucket.contains("five hour") || lowBucket.contains("5h") || lowBucket.contains("5-hour") {
                    winName = "5h"
                } else if lowBucket.contains("week") || lowBucket.contains("7d") {
                    winName = "weekly"
                } else {
                    winName = bucketLabel
                }
                let reset = (cols.count >= 4 && !cols[3].isEmpty) ? parseTimestamp(cols[3]) : nil
                let win = UsageWindow(label: "\(name) \(winName)", usedPct: usedPct, resetsAt: reset)
                if winName == "5h" { fiveH.append(win) } else { others.append(win) }
            }
            windows.append(contentsOf: fiveH)
            windows.append(contentsOf: others)
        }
        return windows
    }

    static func fetchWindows(executable: String) throws -> [UsageWindow] {
        let commands: [[String]] = [
            ["usage", "--json"],
            ["-p", "/usage", "--output-format", "json"],
        ]
        var lastError: Error? = nil

        for args in commands {
            let result = try PosixSubprocess.run(executable: executable, arguments: args)
            let trimmed = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            if result.returnCode != 0 && trimmed.isEmpty {
                let errLine = stripANSI(result.stderr)
                    .split(whereSeparator: \.isNewline)
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .first { !$0.isEmpty } ?? "exited with status \(result.returnCode)"
                lastError = QuotaFetchError.runtime(errLine)
                continue
            }
            do {
                guard let data = result.stdout.data(using: .utf8),
                      let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    throw QuotaFetchError.runtime("unexpected agy JSON root")
                }
                let windows = try parseReport(obj)
                if result.returnCode != 0 || windows.isEmpty {
                    lastError = QuotaFetchError.runtime(
                        result.returnCode != 0 ? "exited with status \(result.returnCode)" : "no usage windows"
                    )
                    continue
                }
                return windows
            } catch {
                lastError = error
            }
        }
        throw lastError ?? QuotaFetchError.runtime("no usage windows")
    }
}

// MARK: - Top-Level Usage Service

enum UsageService {
    private struct ToolFetchResult: Sendable {
        var usage: ToolUsage
        let rawEvents: [UsageEventRecord]?
    }

    private static func fetchOneTool(
        _ tool: UsageTool,
        costDays: Int,
        retentionDays: Int?,
        cutoffTs: Double?,
        config: BackendConfig
    ) -> ToolFetchResult {
        var plan: String? = nil
        var rawEvents: [UsageEventRecord]? = nil
        var resetCredits: [ResetCredit] = []
        var status: ToolStatus = .error

        if let cutoffTs {
            switch tool {
            case .codex:
                rawEvents = LogScanner.scanCodexEvents(cutoffTs: cutoffTs, retentionDays: retentionDays, config: config)
            case .claude:
                rawEvents = LogScanner.scanClaudeEvents(cutoffTs: cutoffTs, retentionDays: retentionDays, config: config)
            case .agy:
                rawEvents = LogScanner.scanAgyEvents(cutoffTs: cutoffTs, retentionDays: retentionDays, config: config)
            }
        }

        do {
            guard let executable = RuntimeEnvironment.findExecutable(tool.rawValue) else {
                throw QuotaFetchError.notInstalled(tool.rawValue)
            }
            let windows: [UsageWindow]
            switch tool {
            case .codex:
                let result = try CodexFetcher.fetchResult(executable: executable)
                plan = CodexFetcher.parsePlan(result)
                windows = CodexFetcher.parseWindows(result)
                resetCredits = CodexFetcher.parseResetCredits(result)
            case .claude:
                let auth = ClaudeFetcher.authInfo(executable: executable)
                plan = auth.plan
                if auth.loggedIn == false {
                    throw QuotaFetchError.notLoggedIn("not logged in")
                }
                windows = try ClaudeFetcher.fetchWindows(executable: executable)
            case .agy:
                windows = try AgyFetcher.fetchWindows(executable: executable)
            }

            if !windows.isEmpty {
                return ToolFetchResult(
                    usage: ToolUsage(
                        tool: tool,
                        status: .ok,
                        plan: plan,
                        apiCost: nil,
                        windows: windows,
                        error: nil,
                        resetCredits: resetCredits
                    ),
                    rawEvents: rawEvents
                )
            }
            return ToolFetchResult(
                usage: ToolUsage(
                    tool: tool,
                    status: .error,
                    plan: plan,
                    apiCost: nil,
                    windows: [],
                    error: "no usage windows",
                    resetCredits: resetCredits
                ),
                rawEvents: rawEvents
            )
        } catch QuotaFetchError.notInstalled(let name) {
            status = .notInstalled
            return ToolFetchResult(
                usage: ToolUsage(tool: tool, status: status, plan: plan, windows: [], error: "\(name) not found", resetCredits: resetCredits),
                rawEvents: rawEvents
            )
        } catch QuotaFetchError.notLoggedIn(let msg) {
            status = .notLoggedIn
            return ToolFetchResult(
                usage: ToolUsage(tool: tool, status: status, plan: plan, windows: [], error: sanitizeError(msg), resetCredits: resetCredits),
                rawEvents: rawEvents
            )
        } catch let err {
            let reason = err.localizedDescription
            if matchesNotLoggedIn(reason) {
                status = .notLoggedIn
            }
            return ToolFetchResult(
                usage: ToolUsage(tool: tool, status: status, plan: plan, windows: [], error: sanitizeError(reason), resetCredits: resetCredits),
                rawEvents: rawEvents
            )
        }
    }

    static func fetchUsageReport(
        costDays: Int = defaultCostDays,
        updatePrices: Bool = false,
        offline: Bool = false,
        config: BackendConfig = .standard
    ) async -> UsageReport {
        let now = Date()
        let userCfg = PricingCatalog.loadUserPrices(config: config)
        let retentionDays = costDays > 0 ? userCfg.historyRetentionDays : nil
        let cutoffTs: Double? = costDays > 0 ? localWindowStart(days: costDays, now: now).timeIntervalSince1970 : nil

        let results: [ToolFetchResult] = await withTaskGroup(of: (Int, ToolFetchResult).self) { group in
            for (idx, tool) in UsageTool.allCases.enumerated() {
                group.addTask(priority: .utility) {
                    let res = fetchOneTool(tool, costDays: costDays, retentionDays: retentionDays, cutoffTs: cutoffTs, config: config)
                    return (idx, res)
                }
            }
            var ordered = Array<ToolFetchResult?>(repeating: nil, count: UsageTool.allCases.count)
            for await (idx, res) in group {
                ordered[idx] = res
            }
            return ordered.compactMap { $0 }
        }

        var toolUsages = results.map(\.usage)
        let rawByIndex = results.map(\.rawEvents)

        var cache = PricingCatalog.loadCatalogCache(config: config)
        var catalog = PricingCatalog.buildEffectiveCatalog(cache: cache, userCfg: userCfg)

        func runPricing(with effective: [String: PricingEntry]) -> Set<String> {
            var unpricedSet = Set<String>()
            for idx in toolUsages.indices {
                let isAnth = toolUsages[idx].tool == .claude
                let cost = PricingCatalog.priceUsageRecords(
                    days: costDays,
                    records: rawByIndex[idx],
                    catalog: effective,
                    userCfg: userCfg,
                    isAnthropic: isAnth,
                    now: now
                )
                toolUsages[idx].apiCost = cost
                if let cost {
                    for item in cost.unpricedList where item.model != PricingCatalog.unknownAgyModel {
                        unpricedSet.insert(item.model)
                    }
                }
            }
            return unpricedSet
        }

        let envOffline = ProcessInfo.processInfo.environment["AI_USAGE_OFFLINE"]?.lowercased()
        let isOffline = offline || envOffline == "1" || envOffline == "true" || envOffline == "yes"

        let unpricedModels = costDays > 0 ? runPricing(with: catalog) : Set<String>()
        var updateVerified = false
        if costDays > 0 || updatePrices {
            let syncRes = await PricingCatalog.syncCatalog(
                unpricedModels: unpricedModels,
                userCfg: userCfg,
                force: updatePrices,
                offline: isOffline,
                config: config
            )
            cache = syncRes.cache
            updateVerified = syncRes.verified
            if costDays > 0 {
                catalog = PricingCatalog.buildEffectiveCatalog(cache: cache, userCfg: userCfg)
                _ = runPricing(with: catalog)
            }
        }

        let pricing = PricingCatalog.pricingMetadata(
            cache: cache,
            userCfg: userCfg,
            updateVerified: updateVerified,
            config: config
        )
        return UsageReport(
            generatedAt: Date(),
            resetWarnDays: resetWarnDaysDefault,
            tools: toolUsages,
            pricing: pricing
        )
    }

    static func fetchAnalyticsReport(
        days: Int,
        useCache: Bool = true,
        config: BackendConfig = .standard
    ) -> AnalyticsReport {
        LogScanner.buildAnalyticsReport(days: days, useCache: useCache, config: config)
    }

    static func syncCatalogOnly(config: BackendConfig = .standard) async -> PricingInfo {
        let userCfg = PricingCatalog.loadUserPrices(config: config)
        let (cache, verified) = await PricingCatalog.syncCatalog(
            unpricedModels: [],
            userCfg: userCfg,
            force: true,
            offline: false,
            config: config
        )
        return PricingCatalog.pricingMetadata(cache: cache, userCfg: userCfg, updateVerified: verified, config: config)
    }
}

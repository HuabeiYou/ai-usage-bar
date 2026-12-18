import AppKit
import Foundation
import SwiftUI
import os

enum ToolMood: String {
    case happy, busy, dizzy, depleted

    var label: String {
        switch self {
        case .happy: L10n.text("energized", zh: "状态充沛")
        case .busy: L10n.text("busy", zh: "忙碌中")
        case .dizzy: L10n.text("running low", zh: "额度偏低")
        case .depleted: L10n.text("quota exhausted", zh: "额度已耗尽")
        }
    }
}

enum UsageTool: String, CaseIterable, Codable, Sendable, Hashable {
    case codex, claude, agy

    var name: String {
        switch self {
        case .codex: "Codex"
        case .claude: "Claude Code"
        case .agy: "Antigravity"
        }
    }

    var shortName: String {
        switch self {
        case .codex: "Codex"
        case .claude: "Claude"
        case .agy: "Agy"
        }
    }

    var filterLabel: String {
        switch self {
        case .codex: "Codex"
        case .claude: "Claude"
        case .agy: "Antigravity"
        }
    }

    var abbreviation: String {
        switch self {
        case .codex: "X"
        case .claude: "C"
        case .agy: "A"
        }
    }

    var charmSymbol: String {
        switch self {
        case .codex: "moon.stars.fill"
        case .claude: "sun.max.fill"
        case .agy: "sparkles"
        }
    }

    @MainActor
    private static var chibiCache: [String: NSImage] = [:]

    @MainActor
    func chibiImage(mood: ToolMood) -> NSImage? {
        let key = "\(rawValue)_\(mood.rawValue)"
        if let cached = Self.chibiCache[key] {
            return cached
        }
        guard let url = Bundle.main.url(forResource: key, withExtension: "png"),
              let image = NSImage(contentsOf: url) else { return nil }
        Self.chibiCache[key] = image
        return image
    }

    var brandNSColor: NSColor {
        switch self {
        case .codex:
            NSColor(name: nil) { appearance in
                appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                    ? .white
                    : NSColor(srgbRed: 0.24, green: 0.23, blue: 0.30, alpha: 1)
            }
        case .claude:
            NSColor(name: nil) { appearance in
                appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                    ? NSColor(srgbRed: 0.89, green: 0.48, blue: 0.27, alpha: 1)
                    : NSColor(srgbRed: 0.80, green: 0.39, blue: 0.20, alpha: 1)
            }
        case .agy:
            NSColor(name: nil) { appearance in
                appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                    ? NSColor(srgbRed: 0.62, green: 0.48, blue: 0.89, alpha: 1)
                    : NSColor(srgbRed: 0.50, green: 0.37, blue: 0.80, alpha: 1)
            }
        }
    }

    var brandColor: Color { Color(nsColor: brandNSColor) }

    var barGradientColors: [Color] {
        switch self {
        case .codex:
            [
                Color(nsColor: NSColor(name: nil) { appearance in
                    appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                        ? NSColor(srgbRed: 0.88, green: 0.87, blue: 0.97, alpha: 1)
                        : NSColor(srgbRed: 0.34, green: 0.33, blue: 0.42, alpha: 1)
                }),
                brandColor,
            ]
        case .claude:
            [
                Color(nsColor: NSColor(name: nil) { appearance in
                    appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                        ? NSColor(srgbRed: 0.94, green: 0.55, blue: 0.30, alpha: 1)
                        : NSColor(srgbRed: 0.85, green: 0.45, blue: 0.23, alpha: 1)
                }),
                Color(nsColor: NSColor(name: nil) { appearance in
                    appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                        ? NSColor(srgbRed: 0.82, green: 0.39, blue: 0.22, alpha: 1)
                        : NSColor(srgbRed: 0.74, green: 0.33, blue: 0.17, alpha: 1)
                }),
            ]
        case .agy:
            [
                Color(nsColor: NSColor(name: nil) { appearance in
                    appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                        ? NSColor(srgbRed: 0.49, green: 0.47, blue: 0.87, alpha: 1)
                        : NSColor(srgbRed: 0.41, green: 0.39, blue: 0.80, alpha: 1)
                }),
                Color(nsColor: NSColor(name: nil) { appearance in
                    appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                        ? NSColor(srgbRed: 0.60, green: 0.45, blue: 0.88, alpha: 1)
                        : NSColor(srgbRed: 0.51, green: 0.36, blue: 0.81, alpha: 1)
                }),
                Color(nsColor: NSColor(name: nil) { appearance in
                    appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                        ? NSColor(srgbRed: 0.74, green: 0.47, blue: 0.93, alpha: 1)
                        : NSColor(srgbRed: 0.64, green: 0.38, blue: 0.85, alpha: 1)
                }),
            ]
        }
    }
}

enum MenuBarDisplayMode: String, CaseIterable, Identifiable, Codable, Sendable, Hashable {
    case all
    case lowest
    case iconOnly = "icon_only"

    var id: String { rawValue }

    var shortLabel: String {
        switch self {
        case .all: L10n.text("All tools", zh: "全部工具")
        case .lowest: L10n.text("Lowest", zh: "最低额度")
        case .iconOnly: L10n.text("Icon only", zh: "仅图标")
        }
    }

    var description: String {
        switch self {
        case .all:
            L10n.text(
                "Show each active tool in the menu bar (X 9 C 61 A 85).",
                zh: "在菜单栏显示所有已启用工具（X 9 C 61 A 85）。"
            )
        case .lowest:
            L10n.text(
                "Show only the tightest quota left (e.g. X 9%).",
                zh: "仅显示剩余最紧张的一项（如 X 9%）。"
            )
        case .iconOnly:
            L10n.text(
                "Compact icon only; tints orange/red when quota is low.",
                zh: "极简仪表图标，额度偏低时自动变橙/红提示。"
            )
        }
    }
}

struct NotificationSettings: Equatable, Codable, Sendable {
    var enabled: Bool = false
    var onReset: Bool = true
    var onLowQuota: Bool = true
    var onExpiringCredit: Bool = true

    enum CodingKeys: String, CodingKey {
        case enabled
        case onReset = "on_reset"
        case onLowQuota = "on_low_quota"
        case onExpiringCredit = "on_expiring_credit"
    }

    init(
        enabled: Bool = false,
        onReset: Bool = true,
        onLowQuota: Bool = true,
        onExpiringCredit: Bool = true
    ) {
        self.enabled = enabled
        self.onReset = onReset
        self.onLowQuota = onLowQuota
        self.onExpiringCredit = onExpiringCredit
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        self.onReset = try c.decodeIfPresent(Bool.self, forKey: .onReset) ?? true
        self.onLowQuota = try c.decodeIfPresent(Bool.self, forKey: .onLowQuota) ?? true
        self.onExpiringCredit = try c.decodeIfPresent(Bool.self, forKey: .onExpiringCredit) ?? true
    }
}

struct UsageWindow: Codable, Sendable, Equatable {
    let label: String
    let usedPct: Int
    let resetsAt: Date?

    var leftPct: Int { max(0, 100 - usedPct) }

    var isWeekly: Bool {
        label.range(of: "weekly", options: [.caseInsensitive, .literal]) != nil
            || label.range(of: "7d", options: [.caseInsensitive, .literal]) != nil
            || label.range(of: "10080m", options: [.caseInsensitive, .literal]) != nil
    }
}

struct WeeklyPace {
    enum Tone {
        case normal, tight, depleted
    }

    static let windowDuration: TimeInterval = 7 * 86_400
    private static let warmupDuration: TimeInterval = 6 * 3600

    let timeLeftFraction: Double
    let forecastText: String?
    let tone: Tone
    let tooltipLine: String

    var color: Color {
        switch tone {
        case .normal: .secondary
        case .tight: Color(nsColor: .systemOrange)
        case .depleted: Color(nsColor: .systemRed)
        }
    }

    init?(window: UsageWindow, now: Date) {
        guard window.isWeekly, let reset = window.resetsAt else { return nil }
        let remaining = max(0, min(Self.windowDuration, reset.timeIntervalSince(now)))
        let elapsed = Self.windowDuration - remaining
        let timeLeftFraction = remaining / Self.windowDuration
        let elapsedFraction = elapsed / Self.windowDuration
        let used = Double(min(max(window.usedPct, 0), 100))
        let left = Double(window.leftPct)

        self.timeLeftFraction = timeLeftFraction

        let timeLeftPct = Int((timeLeftFraction * 100).rounded())
        let remainingDays = remaining / 86_400
        if remainingDays >= 0.25 && window.leftPct > 0 {
            let perDay = Int((left / remainingDays).rounded())
            self.tooltipLine = L10n.text(
                "Time left: \(timeLeftPct)% · ~\(perDay)%/day available (14%/day avg)",
                zh: "剩余时间：\(timeLeftPct)% · 每日约可用 \(perDay)%（均速 14%/天）"
            )
        } else {
            self.tooltipLine = L10n.text("Time left: \(timeLeftPct)%", zh: "剩余时间：\(timeLeftPct)%")
        }

        if window.leftPct == 0 {
            self.forecastText = L10n.text("depleted", zh: "已耗尽")
            self.tone = .depleted
            return
        }

        if remaining <= 60 {
            self.forecastText = nil
            self.tone = .normal
            return
        }

        if elapsed < Self.warmupDuration {
            if used >= 15 {
                self.forecastText = L10n.text("burning fast", zh: "消耗偏快")
                self.tone = .tight
            } else {
                self.forecastText = L10n.text("on track", zh: "进度正常")
                self.tone = .normal
            }
            return
        }

        if used <= 0 {
            self.forecastText = L10n.text("~100% left at reset", zh: "重置时约剩 100%")
            self.tone = .normal
            return
        }

        let projectedUsed = used / elapsedFraction
        if projectedUsed <= 90 {
            let projectedLeft = max(1, min(100, Int((100 - projectedUsed).rounded())))
            self.forecastText = L10n.text("~\(projectedLeft)% left at reset", zh: "重置时约剩 \(projectedLeft)%")
            self.tone = .normal
        } else if projectedUsed >= 110 {
            let earlySeconds = Self.windowDuration * (1 - 100 / projectedUsed)
            if earlySeconds < 3600 {
                self.forecastText = L10n.text("on track", zh: "进度正常")
                self.tone = .normal
            } else {
                let earlyDur = Self.formatEarlyDuration(earlySeconds)
                self.forecastText = L10n.text("runs out ~\(earlyDur) early", zh: "预计提前约 \(earlyDur) 耗尽")
                self.tone = .tight
            }
        } else {
            self.forecastText = L10n.text("on track", zh: "进度正常")
            self.tone = .normal
        }
    }

    private static func formatEarlyDuration(_ seconds: TimeInterval) -> String {
        let hours = seconds / 3600
        if hours < 23.5 {
            let h = max(1, Int(hours.rounded()))
            return L10n.isZh ? "\(h)小时" : "\(h)h"
        }
        let halfDays = Int(((seconds / 86_400) * 2).rounded())
        let unit = L10n.isZh ? "天" : "d"
        return halfDays.isMultiple(of: 2)
            ? "\(halfDays / 2)\(unit)"
            : "\(halfDays / 2).5\(unit)"
    }
}

struct ResetCredit: Codable, Sendable, Equatable {
    let title: String
    let expiresAt: Date?

    func isExpiring(within days: Int, at now: Date) -> Bool {
        guard let expiresAt else { return false }
        let seconds = expiresAt.timeIntervalSince(now)
        return seconds >= 0 && seconds <= Double(days) * 86_400
    }
}

struct ModelCost: Codable, Sendable, Equatable {
    let model: String
    let usd: Double
    let requests: Int
    let tokens: Int
    let cacheHitPct: Double?
}

struct UnpricedModel: Codable, Hashable, Sendable {
    let model: String
    let requests: Int
    let tokens: Int
    let status: String?

    // A catalog update can only help when the log identifies the model.
    var hasModelName: Bool { model != PricingCatalog.unknownAgyModel }
}

struct PricingInfo: Codable, Sendable, Equatable {
    let source: String
    let fetchedAt: Date?
    let ageHours: Double?
    let lastError: String?
    let pricesPath: String?
    let configErrors: [String]?
    let updateVerified: Bool?
}

struct ApiCost: Codable, Sendable, Equatable {
    let days: Int
    let usd: Double
    let requests: Int
    let tokens: Int
    let inputTokens: Int?
    let cacheReadTokens: Int?
    let cacheHitPct: Double?
    let dates: [String]?
    let dailyUsd: [Double]?
    let models: [ModelCost]
    let unpriced: [UnpricedModel]?

    var unpricedList: [UnpricedModel] { unpriced ?? [] }
}

enum ToolStatus: String, Codable, Sendable {
    case ok
    case notInstalled = "not_installed"
    case notLoggedIn = "not_logged_in"
    case error
}

struct ToolUsage: Codable, Sendable {
    let tool: UsageTool
    let status: ToolStatus?
    let plan: String?
    var apiCost: ApiCost?
    let windows: [UsageWindow]
    let error: String?
    let resetCredits: [ResetCredit]
    var staleSince: Date? = nil
    var staleError: String? = nil

    enum CodingKeys: String, CodingKey {
        case tool, status, plan, apiCost, windows, error, resetCredits
    }

    init(
        tool: UsageTool,
        status: ToolStatus?,
        plan: String? = nil,
        apiCost: ApiCost? = nil,
        windows: [UsageWindow],
        error: String?,
        resetCredits: [ResetCredit] = [],
        staleSince: Date? = nil,
        staleError: String? = nil
    ) {
        self.tool = tool
        self.status = status
        self.plan = plan
        self.apiCost = apiCost
        self.windows = windows
        self.error = error
        self.resetCredits = resetCredits
        self.staleSince = staleSince
        self.staleError = staleError
    }

    var isInactive: Bool {
        status == .notInstalled || status == .notLoggedIn
    }

    var isTransientError: Bool {
        error != nil && !isInactive
    }

    func lowestLeft(at now: Date = Date()) -> Int? {
        guard !windows.isEmpty && (error == nil || staleSince != nil) else { return nil }
        let active = staleSince == nil
            ? windows
            : windows.filter { w in w.resetsAt.map { $0 > now } ?? true }
        return active.map(\.leftPct).min()
    }

    var lowestLeft: Int? {
        lowestLeft(at: Date())
    }

    var mood: ToolMood {
        if error != nil && staleSince == nil { return .dizzy }
        guard let left = lowestLeft else { return .happy }
        switch left {
        case ...0: return .depleted
        case ..<20: return .dizzy
        case ..<50: return .busy
        default: return .happy
        }
    }

    func preservingWindows(from previous: ToolUsage, asOf date: Date) -> ToolUsage {
        ToolUsage(
            tool: tool,
            status: previous.status,
            plan: plan ?? previous.plan,
            apiCost: apiCost ?? previous.apiCost,
            windows: previous.windows,
            error: nil,
            resetCredits: previous.resetCredits,
            staleSince: previous.staleSince ?? date,
            staleError: error
        )
    }
}

struct ApiCostSummary {
    let days: Int
    let segments: [(tool: UsageTool, cost: ApiCost)]
    let totalUsd: Double
    let overallCacheHitPct: Double?
    let unpriced: [(tool: UsageTool, item: UnpricedModel)]

    var missingPrices: [(tool: UsageTool, item: UnpricedModel)] {
        unpriced.filter { $0.item.hasModelName }
    }
}

struct UsageReport: Codable, Sendable {
    let generatedAt: Date
    let resetWarnDays: Int
    var tools: [ToolUsage]
    var pricing: PricingInfo?

    subscript(tool: UsageTool) -> ToolUsage? {
        tools.first { $0.tool == tool }
    }

    var visibleTools: [UsageTool] {
        let active = UsageTool.allCases.filter { tool in
            guard let usage = self[tool] else { return false }
            return !usage.isInactive
        }
        return active.isEmpty ? UsageTool.allCases : active
    }

    var apiCostSegments: [(tool: UsageTool, cost: ApiCost)] {
        UsageTool.allCases.compactMap { tool in
            guard let usage = self[tool], let cost = usage.apiCost else { return nil }
            if usage.isInactive && cost.usd <= 0 && cost.unpricedList.isEmpty {
                return nil
            }
            return (tool, cost)
        }
    }

    var apiCostSummary: ApiCostSummary? {
        let segments = apiCostSegments
        guard let first = segments.first else { return nil }
        let totalUsd = segments.reduce(0) { $0 + $1.cost.usd }
        let totalIn = segments.reduce(0) { $0 + ($1.cost.inputTokens ?? 0) }
        let totalCr = segments.reduce(0) { $0 + ($1.cost.cacheReadTokens ?? 0) }
        let overallHit: Double? = totalIn > 0 ? (Double(totalCr) / Double(totalIn) * 100.0) : nil
        let unpriced: [(tool: UsageTool, item: UnpricedModel)] = segments.flatMap { seg in
            seg.cost.unpricedList.map { (seg.tool, $0) }
        }
        return ApiCostSummary(
            days: first.cost.days,
            segments: segments,
            totalUsd: totalUsd,
            overallCacheHitPct: overallHit,
            unpriced: unpriced
        )
    }
}

struct DailySeries: Codable, Sendable, Equatable {
    let usd: [Double]
    let requests: [Int]
    let tokens: [Int]
    let inputTokens: [Int]
    let cacheReadTokens: [Int]
    let missingPriceRequests: [Int]
    let unnamedTokens: [Int]
}

struct AnalyticsToolReport: Codable, Sendable, Equatable {
    let tool: UsageTool
    let installed: Bool
    let hasUsage: Bool
    let earliestDate: String?
    let error: String?
    let usd: Double
    let requests: Int
    let tokens: Int
    let inputTokens: Int
    let cacheReadTokens: Int
    let cacheHitPct: Double?
    let lowerBound: Bool
    let daily: DailySeries
    let models: [ModelCost]
    let unpriced: [UnpricedModel]

    // The estimate still excludes unnamed usage. Only actionable pricing
    // issues and actual scan errors warrant a warning in the interface.
    var hasPriceWarning: Bool { error != nil || unpriced.contains(where: \.hasModelName) }
    var unnamedTokens: Int { unpriced.reduce(0) { $0 + ($1.hasModelName ? 0 : $1.tokens) } }
}

struct AnalyticsReport: Codable, Sendable {
    let schema: Int
    let generatedAt: Date
    let days: Int
    let start: Date
    let end: Date
    let dates: [String]
    let parsedDates: [Date]
    let lowerBound: Bool
    let tools: [AnalyticsToolReport]
    let pricing: PricingInfo?

    enum CodingKeys: String, CodingKey {
        case schema, generatedAt, days, start, end, dates, lowerBound, tools, pricing
    }

    init(
        schema: Int = 1,
        generatedAt: Date,
        days: Int,
        start: Date,
        end: Date,
        dates: [String],
        lowerBound: Bool,
        tools: [AnalyticsToolReport],
        pricing: PricingInfo?
    ) {
        self.schema = schema
        self.generatedAt = generatedAt
        self.days = days
        self.start = start
        self.end = end
        self.dates = dates
        self.parsedDates = dates.compactMap(parseLocalYMD)
        self.lowerBound = lowerBound
        self.tools = tools
        self.pricing = pricing
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schema = try c.decode(Int.self, forKey: .schema)
        generatedAt = try c.decode(Date.self, forKey: .generatedAt)
        days = try c.decode(Int.self, forKey: .days)
        start = try c.decode(Date.self, forKey: .start)
        end = try c.decode(Date.self, forKey: .end)
        let rawDates = try c.decode([String].self, forKey: .dates)
        dates = rawDates
        parsedDates = rawDates.compactMap(parseLocalYMD)
        lowerBound = try c.decode(Bool.self, forKey: .lowerBound)
        tools = try c.decode([AnalyticsToolReport].self, forKey: .tools)
        pricing = try c.decodeIfPresent(PricingInfo.self, forKey: .pricing)
    }

    subscript(tool: UsageTool) -> AnalyticsToolReport? {
        tools.first { $0.tool == tool }
    }

    var visibleTools: [UsageTool] {
        let active = UsageTool.allCases.filter { tool in
            self[tool]?.hasUsage == true
        }
        if !active.isEmpty { return active }
        let installed = UsageTool.allCases.filter { self[$0]?.installed == true }
        return installed.isEmpty ? UsageTool.allCases : installed
    }

    var hasAnyUsage: Bool {
        tools.contains { $0.hasUsage }
    }
}

struct AppSettings: Sendable, Equatable {
    let pricesPath: String
    let settingsPath: String
    let dbPath: String
    let dbSizeBytes: Int64
    let historyRetentionDays: Int?
    let menuBarMode: MenuBarDisplayMode
    let showAvatars: Bool
    let language: AppLanguage
    let notifications: NotificationSettings
    let errors: [String]
}

enum RetentionOption: Hashable, Identifiable {
    case forever
    case days(Int)

    static let presets: [RetentionOption] = [.forever, .days(90), .days(180), .days(365)]

    var id: Int { rawDays ?? 0 }

    var rawDays: Int? {
        switch self {
        case .forever: nil
        case .days(let n): n
        }
    }

    var label: String {
        switch self {
        case .forever: L10n.text("Forever", zh: "永久保留")
        case .days(365): L10n.text("1 year", zh: "1 年")
        case .days(let n): L10n.text("\(n) days", zh: "\(n) 天")
        }
    }

    static func from(days: Int?) -> RetentionOption {
        guard let days else { return .forever }
        return .days(days)
    }
}

enum ReportTimeframe: Int, CaseIterable, Identifiable {
    case week = 7
    case month = 30
    case quarter = 90

    var id: Int { rawValue }
    var shortLabel: String {
        L10n.isZh ? "\(rawValue)天" : "\(rawValue)d"
    }
}

enum ReportMetric: String, CaseIterable, Identifiable {
    case apiValue
    case tokens
    case cacheHit

    init(savedValue: String) {
        self = savedValue == "requests" ? .tokens : ReportMetric(rawValue: savedValue) ?? .apiValue
    }

    var id: String { rawValue }
    var label: String {
        switch self {
        case .apiValue: L10n.text("API Value", zh: "API 价值")
        case .tokens: L10n.text("Tokens", zh: "Token 数")
        case .cacheHit: L10n.text("Cache Hit", zh: "缓存命中")
        }
    }
}

struct BackendConfig: Sendable {
    let homeDir: String
    let cacheDir: String
    let dataDir: String
    let configDir: String
    let codexHomeOverride: String?
    let claudeProjectsOverride: String?
    let agyTranscriptRootsOverride: [String]?
    let disableZstd: Bool

    var catalogPath: String { cacheDir + "/catalog.json" }
    var catalogLockPath: String { cacheDir + "/catalog.lock" }
    var scanDBPath: String { dataDir + "/usage.sqlite" }
    var scanLockPath: String { dataDir + "/scan.lock" }
    var legacyScanDBPath: String { cacheDir + "/usage.sqlite" }
    var pricesPath: String { configDir + "/prices.json" }
    var pricesLockPath: String { configDir + "/prices.lock" }
    var settingsPath: String { configDir + "/settings.json" }
    var settingsLockPath: String { configDir + "/settings.lock" }

    static var standard: BackendConfig {
        let home = NSHomeDirectory()
        return BackendConfig(
            homeDir: home,
            cacheDir: home + "/.cache/ai-usage",
            dataDir: home + "/.local/share/ai-usage",
            configDir: home + "/.config/ai-usage",
            codexHomeOverride: nil,
            claudeProjectsOverride: nil,
            agyTranscriptRootsOverride: nil,
            disableZstd: false
        )
    }
}

// MARK: - Formatting & Date Helpers

func formatUSD(_ amount: Double, exact: Bool = false) -> String {
    let decimals = (exact || amount < 10) ? 2 : 0
    return "$" + amount.formatted(
        .number
            .locale(Locale(identifier: "en_US"))
            .precision(.fractionLength(decimals))
    )
}

func formatCompactUSD(_ amount: Double) -> String {
    if amount >= 1_000_000 {
        return String(format: "$%.1fM", amount / 1_000_000)
    }
    if amount >= 1_000 {
        return String(format: "$%.1fk", amount / 1_000)
    }
    if amount >= 10 {
        return String(format: "$%.0f", amount)
    }
    return formatUSD(amount, exact: true)
}

func formatCompactCount(_ count: Int) -> String {
    guard count >= 1_000 else { return count.formatted() }
    let units = ["k", "M", "B", "T"]
    var value = Double(count) / 1_000
    var index = 0
    while (value * 10).rounded() >= 10_000, index < units.count - 1 {
        value /= 1_000
        index += 1
    }
    return String(format: "%.1f", value) + units[index]
}

func formatCatalogStatus(_ pricing: PricingInfo?) -> String {
    let prefix = L10n.text("Catalog: ", zh: "价格目录：")
    let builtinLabel = L10n.text("built-in", zh: "内置")
    guard let pricing else { return "\(prefix)\(builtinLabel)" }
    let sourceLabel: String
    switch pricing.source {
    case "litellm": sourceLabel = "LiteLLM"
    case "models.dev": sourceLabel = "models.dev"
    case "litellm+models.dev": sourceLabel = "LiteLLM + models.dev"
    default: sourceLabel = builtinLabel
    }
    if let ageHours = pricing.ageHours {
        let ageStr: String
        if ageHours < 1 {
            let mins = max(1, Int((ageHours * 60).rounded()))
            ageStr = L10n.text("\(mins)m ago", zh: "\(mins) 分钟前")
        } else if ageHours < 48 {
            let hrs = Int(ageHours.rounded())
            ageStr = L10n.text("\(hrs)h ago", zh: "\(hrs) 小时前")
        } else {
            let days = Int((ageHours / 24).rounded())
            ageStr = L10n.text("\(days)d ago", zh: "\(days) 天前")
        }
        return "\(prefix)\(sourceLabel) · \(ageStr)"
    }
    return "\(prefix)\(sourceLabel)"
}

func formatCachePct(_ pct: Double, decimals: Int = 1) -> String {
    pct.formatted(
        .number
            .locale(Locale(identifier: "en_US"))
            .precision(.fractionLength(decimals))
    ) + "%"
}

func warningColor(forLeft percent: Int) -> NSColor? {
    switch percent {
    case ...5: .systemRed
    case ...20: .systemOrange
    default: nil
    }
}

func relativeDuration(until date: Date?, from now: Date, lang: ResolvedLanguage? = nil) -> String {
    guard let date else { return "-" }
    let minutes = max(0, Int(date.timeIntervalSince(now) / 60))
    let hours = minutes / 60
    if (lang ?? L10n.resolved).isChinese {
        if hours >= 24 { return "\(hours / 24)天 \(hours % 24)小时 \(minutes % 60)分" }
        if hours >= 1 { return "\(hours)小时 \(minutes % 60)分" }
        return "\(minutes)分钟"
    }
    if hours >= 24 { return "\(hours / 24)d \(hours % 24)h \(minutes % 60)m" }
    if hours >= 1 { return "\(hours)h \(minutes % 60)m" }
    return "\(minutes)m"
}

func parseLocalYMD(_ text: String) -> Date? {
    let parts = text.split(separator: "-")
    guard parts.count == 3,
          let year = Int(parts[0]),
          let month = Int(parts[1]),
          let day = Int(parts[2]) else { return nil }
    var comps = DateComponents()
    comps.year = year
    comps.month = month
    comps.day = day
    return Calendar.current.date(from: comps)
}

func formatLocalYMD(_ date: Date, calendar: Calendar = .current) -> String {
    let c = calendar.dateComponents([.year, .month, .day], from: date)
    return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
}

func localWindowStart(days: Int, now: Date = Date(), calendar: Calendar = .current) -> Date {
    let todayStart = calendar.startOfDay(for: now)
    return calendar.date(byAdding: .day, value: -(days - 1), to: todayStart) ?? todayStart
}

func roundHalfToEven(_ value: Double, places: Int) -> Double {
    let factor = pow(10.0, Double(places))
    return (value * factor).rounded(.toNearestOrEven) / factor
}

/// Fast zero-allocation ISO-8601 UTC / offset timestamp parser matching Python's `parse_iso_utc`.
/// Supports `YYYY-MM-DD[T| ]HH:MM:SS[.fractional][Z|±HH:MM|±HHMM]` (or date-only `YYYY-MM-DD`).
func parseISOUTCTimestamp(_ raw: String) -> Double? {
    let bytes = Array(raw.utf8)
    let count = bytes.count
    guard count >= 10 else { return nil }

    func digit(_ idx: Int) -> Int? {
        guard idx < count else { return nil }
        let b = bytes[idx]
        guard b >= 48 && b <= 57 else { return nil }
        return Int(b - 48)
    }

    func parseInt(_ start: Int, _ len: Int) -> Int? {
        guard start + len <= count else { return nil }
        var acc = 0
        for i in start..<(start + len) {
            guard let d = digit(i) else { return nil }
            acc = acc * 10 + d
        }
        return acc
    }

    guard let year = parseInt(0, 4),
          bytes[4] == 45,
          let month = parseInt(5, 2),
          bytes[7] == 45,
          let day = parseInt(8, 2),
          month >= 1 && month <= 12,
          day >= 1 && day <= 31 else {
        return nil
    }

    var hour = 0
    var minute = 0
    var second = 0
    var frac: Double = 0.0
    var tzOffsetSeconds = 0
    var idx = 10

    if idx < count {
        let sep = bytes[idx]
        guard sep == 84 || sep == 116 || sep == 32 else { return nil } // T, t, or space
        idx += 1
        guard let h = parseInt(idx, 2) else { return nil }
        hour = h
        idx += 2
        if idx < count && bytes[idx] == 58 { idx += 1 }
        if idx + 2 <= count, let m = parseInt(idx, 2) {
            minute = m
            idx += 2
        }
        if idx < count && bytes[idx] == 58 {
            idx += 1
            guard let s = parseInt(idx, 2) else { return nil }
            second = s
            idx += 2
        }
        if idx < count && (bytes[idx] == 46 || bytes[idx] == 44) {
            idx += 1
            var scale = 0.1
            var sawDigit = false
            while idx < count, let d = digit(idx) {
                sawDigit = true
                frac += Double(d) * scale
                scale *= 0.1
                idx += 1
            }
            guard sawDigit else { return nil }
        }
        if idx < count {
            let tz = bytes[idx]
            if tz == 90 || tz == 122 { // Z / z
                idx += 1
                guard idx == count else { return nil }
            } else if tz == 43 || tz == 45 { // + / -
                let sign = (tz == 43) ? 1 : -1
                idx += 1
                guard let tzH = parseInt(idx, 2) else { return nil }
                idx += 2
                var tzM = 0
                if idx < count {
                    if bytes[idx] == 58 { idx += 1 }
                    guard let m = parseInt(idx, 2) else { return nil }
                    tzM = m
                    idx += 2
                }
                guard idx == count, tzH <= 23, tzM <= 59 else { return nil }
                tzOffsetSeconds = sign * (tzH * 3600 + tzM * 60)
            } else {
                return nil
            }
        }
    }

    guard hour >= 0 && hour <= 23, minute >= 0 && minute <= 59, second >= 0 && second <= 60 else {
        return nil
    }

    // Civil-from-days (Howard Hinnant algorithm) — exact Gregorian UTC epoch without locks/formatters.
    let y = year - (month <= 2 ? 1 : 0)
    let era = (y >= 0 ? y : y - 399) / 400
    let yoe = y - era * 400
    let doy = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
    let daysSinceEpoch = era * 146097 + doe - 719468
    let secs = Double(daysSinceEpoch) * 86_400.0
        + Double(hour * 3600 + minute * 60 + second - tzOffsetSeconds)
        + frac
    return secs
}

func parseISOUTCDate(_ raw: String) -> Date? {
    guard let ts = parseISOUTCTimestamp(raw) else { return nil }
    return Date(timeIntervalSince1970: ts)
}

// MARK: - Runtime Environment (Official CLI Discovery, Zero Python)

enum RuntimeEnvironment {
    struct Resolved: Sendable {
        let environment: [String: String]
        let pathDirs: [String]
    }

    private static let discoverLock = NSLock()
    private static let cache = OSAllocatedUnfairLock<Resolved?>(initialState: nil)

    nonisolated static func resolved() -> Resolved {
        if let cached = cache.withLock({ $0 }) {
            return cached
        }
        discoverLock.lock()
        defer { discoverLock.unlock() }
        if let cached = cache.withLock({ $0 }) {
            return cached
        }
        let fresh = discover()
        cache.withLock { $0 = fresh }
        return fresh
    }

    nonisolated static func findExecutable(_ name: String) -> String? {
        let fm = FileManager.default
        if name.contains("/") {
            return fm.isExecutableFile(atPath: name) ? name : nil
        }
        for dir in resolved().pathDirs {
            let candidate = "\(dir)/\(name)"
            if fm.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }
        return nil
    }

    nonisolated static func findZstdBinary() -> String? {
        if let found = findExecutable("zstd") {
            return found
        }
        let fm = FileManager.default
        for candidate in ["/opt/homebrew/bin/zstd", "/usr/local/bin/zstd"] {
            if fm.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }
        return nil
    }

    nonisolated static func codexHomeDir(config: BackendConfig = .standard) -> String {
        if let override = config.codexHomeOverride, !override.isEmpty {
            return override
        }
        if let envVal = resolved().environment["CODEX_HOME"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !envVal.isEmpty {
            return (envVal as NSString).expandingTildeInPath
        }
        return config.homeDir + "/.codex"
    }

    nonisolated static func claudeProjectsDir(config: BackendConfig = .standard) -> String {
        if let override = config.claudeProjectsOverride, !override.isEmpty {
            return override
        }
        if let envVal = resolved().environment["CLAUDE_CONFIG_DIR"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !envVal.isEmpty {
            return ((envVal as NSString).expandingTildeInPath) + "/projects"
        }
        return config.homeDir + "/.claude/projects"
    }

    nonisolated private static func discover() -> Resolved {
        let home = NSHomeDirectory()
        let fm = FileManager.default
        var env = ProcessInfo.processInfo.environment

        let shellEnv = readLoginShellEnv()
        for key in ["CODEX_HOME", "CLAUDE_CONFIG_DIR"] {
            if let val = shellEnv[key], !val.isEmpty {
                env[key] = val
            }
        }

        var pathParts: [String] = []
        var seen = Set<String>()
        func addPath(_ entry: String) {
            let trimmed = entry.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seen.insert(trimmed).inserted else { return }
            pathParts.append(trimmed)
        }

        if let shellPath = shellEnv["PATH"] {
            for p in shellPath.split(separator: ":") {
                addPath(String(p))
            }
        }
        if let procPath = env["PATH"] {
            for p in procPath.split(separator: ":") {
                addPath(String(p))
            }
        }
        for fallback in [
            home + "/.local/bin",
            "/opt/homebrew/bin",
            "/usr/local/bin",
            home + "/.volta/bin",
            home + "/.bun/bin",
            home + "/.fnm/current/bin",
            home + "/.asdf/shims",
            home + "/.mise/shims",
        ] {
            addPath(fallback)
        }
        let nvmRoot = home + "/.nvm/versions/node"
        if let entries = try? fm.contentsOfDirectory(atPath: nvmRoot) {
            for name in entries.sorted().reversed() {
                let candidate = "\(nvmRoot)/\(name)/bin"
                if fm.fileExists(atPath: candidate) {
                    addPath(candidate)
                    break
                }
            }
        }
        for sys in ["/usr/bin", "/bin", "/usr/sbin", "/sbin"] {
            addPath(sys)
        }
        env["PATH"] = pathParts.joined(separator: ":")

        return Resolved(environment: env, pathDirs: pathParts)
    }

    nonisolated private static func readLoginShellEnv() -> [String: String] {
        let shell = ProcessInfo.processInfo.environment["SHELL"].flatMap { !$0.isEmpty ? $0 : nil } ?? "/bin/zsh"
        let marker = "__AI_USAGE_ENV_START__"
        // Use PosixSubprocess (own process group + poll deadline + group SIGKILL) so background
        // daemons launched from .zshrc cannot hold stdout open and hang launch.
        guard let output = try? PosixSubprocess.runRaw(
            executable: shell,
            arguments: ["-lic", "printf '\(marker)\\0'; env -0"],
            environment: ProcessInfo.processInfo.environment,
            timeoutSecs: 3.0,
            captureStderr: false
        ), output.returnCode == 0 else {
            return [:]
        }
        let data = output.stdout
        var slices = data.split(separator: 0, omittingEmptySubsequences: false)
        // Skip any stdout noise printed by shell rc files before our marker.
        if let markerIdx = slices.firstIndex(where: { String(data: Data($0), encoding: .utf8)?.hasSuffix(marker) == true }) {
            slices = Array(slices.dropFirst(markerIdx + 1))
        }
        var result: [String: String] = [:]
        for slice in slices where !slice.isEmpty {
            guard let line = String(data: Data(slice), encoding: .utf8),
                  let eq = line.firstIndex(of: "=") else { continue }
            let key = String(line[..<eq])
            let val = String(line[line.index(after: eq)...])
            result[key] = val
        }
        return result
    }
}

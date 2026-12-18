import AppKit
import Combine
import Foundation
import SwiftUI

// MARK: - Usage Store

@MainActor
final class UsageStore: ObservableObject {
    @Published private(set) var report: UsageReport?
    @Published private(set) var isRefreshing = false
    @Published private(set) var isUpdatingPrices = false
    @Published private(set) var justUpdatedCatalog = false
    @Published private(set) var refreshError: String?
    @Published private(set) var catalogUpdateError: String?
    @Published private(set) var priceActionError: String?
    @Published var isPopoverOpen = false

    var onCatalogUpdated: ((AnalyticsReport?) -> Void)?
    var onReportUpdated: ((_ previous: UsageReport?, _ current: UsageReport) -> Void)?
    var onWeeklyScan: ((Task<AnalyticsReport, Never>) -> Void)?

    private var timer: Timer?
    private var wakeObserver: (any NSObjectProtocol)?
    private var wakeDelayTask: Task<Void, Never>?
    private var retryTask: Task<Void, Never>?
    private var retryAttempt = 0
    private var queuedRefreshUpdatePrices: Bool?
    private var lastObservedPricesMtime: Date?
    private var inFlightPricesMtime: Date?
    private var hasInFlightPricesMtime = false
    private var lastGoodTools: [UsageTool: (usage: ToolUsage, at: Date)] = [:]

    private static let retryDelays: [TimeInterval] = [60, 120, 300]

    private var pricesPath: String {
        report?.pricing?.pricesPath ?? BackendConfig.standard.pricesPath
    }

    private func currentPricesMtime() -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: pricesPath))?[.modificationDate] as? Date
    }

    func start() {
        let timer = Timer(timeInterval: 600, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        timer.tolerance = 60
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.scheduleWakeRefresh() }
        }
        refresh()
    }

    func stop() {
        timer?.invalidate()
        wakeDelayTask?.cancel()
        retryTask?.cancel()
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
        }
    }

    private func scheduleWakeRefresh() {
        wakeDelayTask?.cancel()
        wakeDelayTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 20_000_000_000)
            guard !Task.isCancelled else { return }
            self?.refresh()
        }
    }

    private func scheduleRetryIfNeeded() {
        retryTask?.cancel()
        let idx = min(retryAttempt, Self.retryDelays.count - 1)
        let delay = Self.retryDelays[idx]
        retryAttempt += 1
        retryTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.refresh()
        }
    }

    func checkPricesFileChanged() {
        guard report != nil else { return }
        let mtime = currentPricesMtime()
        if isRefreshing && hasInFlightPricesMtime && mtime == inFlightPricesMtime {
            return
        }
        if mtime != lastObservedPricesMtime {
            refresh()
        }
    }

    private func mergePreservingLastGood(_ incoming: UsageReport) -> (merged: UsageReport, hadTransientError: Bool) {
        var mergedTools: [ToolUsage] = []
        var anyTransient = false
        for toolUsage in incoming.tools {
            if toolUsage.isTransientError {
                anyTransient = true
                if let prev = lastGoodTools[toolUsage.tool] {
                    mergedTools.append(toolUsage.preservingWindows(from: prev.usage, asOf: prev.at))
                } else {
                    mergedTools.append(toolUsage)
                }
            } else {
                if toolUsage.error == nil && !toolUsage.windows.isEmpty {
                    lastGoodTools[toolUsage.tool] = (toolUsage, incoming.generatedAt)
                } else if toolUsage.isInactive {
                    lastGoodTools.removeValue(forKey: toolUsage.tool)
                }
                mergedTools.append(toolUsage)
            }
        }
        var updated = incoming
        updated.tools = mergedTools
        return (updated, anyTransient)
    }

    func refresh(updatePrices: Bool = false) {
        retryTask?.cancel()
        wakeDelayTask?.cancel()
        if isRefreshing {
            if let existing = queuedRefreshUpdatePrices {
                queuedRefreshUpdatePrices = existing || updatePrices
            } else {
                queuedRefreshUpdatePrices = updatePrices
            }
            if updatePrices {
                isUpdatingPrices = true
            }
            return
        }
        isRefreshing = true
        if updatePrices {
            isUpdatingPrices = true
            catalogUpdateError = nil
        }
        priceActionError = nil
        let startPricesMtime = currentPricesMtime()
        inFlightPricesMtime = startPricesMtime
        hasInFlightPricesMtime = true

        let scan = Task.detached(priority: .utility) { await UsageService.scanWeek() }
        onWeeklyScan?(Task { await scan.value.report })

        Task {
            let previousReport = report
            let (rawReport, repriced) = await Task.detached(priority: .utility) {
                await UsageService.fetchUsageReport(scan: scan, updatePrices: updatePrices)
            }.value

            let (newReport, hadTransientError) = mergePreservingLastGood(rawReport)
            report = newReport
            refreshError = nil
            lastObservedPricesMtime = startPricesMtime

            let hasUnpriced = !(newReport.apiCostSummary?.missingPrices.isEmpty ?? true)
            let syncErr = newReport.pricing?.lastError
            let verified = (newReport.pricing?.updateVerified == true) && (syncErr?.isEmpty ?? true)
            if updatePrices {
                catalogUpdateError = (syncErr?.isEmpty == false)
                    ? L10n.text("Catalog sync failed: \(syncErr!)", zh: "价格目录同步失败：\(syncErr!)")
                    : nil
                justUpdatedCatalog = hasUnpriced && verified
            } else {
                if syncErr?.isEmpty ?? true {
                    catalogUpdateError = nil
                }
                if !hasUnpriced {
                    justUpdatedCatalog = false
                }
            }

            onReportUpdated?(previousReport, newReport)

            if hadTransientError {
                scheduleRetryIfNeeded()
            } else {
                retryAttempt = 0
            }
            if currentPricesMtime() != startPricesMtime {
                queuedRefreshUpdatePrices = queuedRefreshUpdatePrices ?? false
            } else if let repriced {
                onCatalogUpdated?(repriced)
            }

            isRefreshing = false
            isUpdatingPrices = false
            inFlightPricesMtime = nil
            hasInFlightPricesMtime = false
            if let nextUpdatePrices = queuedRefreshUpdatePrices {
                queuedRefreshUpdatePrices = nil
                refresh(updatePrices: nextUpdatePrices)
            }
        }
    }

    func syncCatalogOnly() {
        guard !isUpdatingPrices else { return }
        isUpdatingPrices = true
        catalogUpdateError = nil
        Task {
            let pricing = await Task.detached(priority: .utility) {
                await UsageService.syncCatalogOnly()
            }.value
            if var current = report {
                current.pricing = pricing
                report = current
            }
            if let syncErr = pricing.lastError, !syncErr.isEmpty {
                catalogUpdateError = L10n.text("Catalog sync failed: \(syncErr)", zh: "价格目录同步失败：\(syncErr)")
            } else {
                catalogUpdateError = nil
            }
            onCatalogUpdated?(nil)
            isUpdatingPrices = false
        }
    }

    func editPrices(for models: [String]) {
        priceActionError = nil
        let targetPath = pricesPath
        Task {
            do {
                let path = try await Task.detached(priority: .utility) {
                    if models.isEmpty {
                        return try PricingCatalog.ensurePricesFile()
                    }
                    return try PricingCatalog.addPriceStubs(models)
                }.value
                let openPath = path.isEmpty ? targetPath : path
                NSWorkspace.shared.open(URL(fileURLWithPath: openPath))
            } catch {
                priceActionError = error.localizedDescription
                if FileManager.default.fileExists(atPath: targetPath) {
                    NSWorkspace.shared.open(URL(fileURLWithPath: targetPath))
                }
            }
        }
    }

    func footer(at now: Date) -> String {
        if isUpdatingPrices { return L10n.text("Updating pricing catalog…", zh: "正在更新价格目录…") }
        if isRefreshing { return L10n.text("Refreshing…", zh: "正在刷新…") }
        if let refreshError { return refreshError }
        guard let report else { return L10n.text("Waiting for usage…", zh: "正在获取用量…") }
        let oldestStale = report.tools.compactMap(\.staleSince).min()
        if let staleDate = oldestStale {
            let timeStr = L10n.formatTimeHM(staleDate)
            return L10n.text("Some limits stale · as of \(timeStr)", zh: "部分数据已过期 · 截至 \(timeStr)")
        }
        let minutes = max(0, Int(now.timeIntervalSince(report.generatedAt) / 60))
        if minutes >= 20 {
            let timeStr = L10n.formatTimeHM(report.generatedAt)
            return L10n.text("Stale · as of \(timeStr)", zh: "数据已过期 · 截至 \(timeStr)")
        }
        return minutes == 0
            ? L10n.text("Updated just now", zh: "刚刚更新")
            : L10n.text("Updated \(minutes) min ago", zh: "\(minutes) 分钟前更新")
    }
}

// MARK: - Popover Navigation

enum PopoverScreen: String, CaseIterable, Identifiable, Hashable {
    case usage
    case analytics

    var id: String { rawValue }
    var label: String {
        switch self {
        case .usage: L10n.text("Usage", zh: "额度")
        case .analytics: L10n.text("Analytics", zh: "统计")
        }
    }
}

@MainActor
final class PopoverNavigation: ObservableObject {
    @Published private(set) var screen: PopoverScreen = .usage
    @Published private(set) var isForward = true
    @Published var showingTrustInfo = false
    @Published var isDetached = false
    @Published var availableScreenHeight: CGFloat = NSScreen.main?.visibleFrame.height ?? 900

    var onEnterAnalytics: (() -> Void)?
    var onLeaveAnalytics: (() -> Void)?

    func toggleTrustInfo() {
        withAnimation(.easeOut(duration: 0.16)) {
            showingTrustInfo.toggle()
        }
    }

    func dismissTrustInfo() {
        guard showingTrustInfo else { return }
        withAnimation(.easeOut(duration: 0.16)) {
            showingTrustInfo = false
        }
    }

    func goToAnalytics() {
        if showingTrustInfo {
            showingTrustInfo = false
        }
        guard screen != .analytics else { return }
        isForward = true
        withAnimation(.easeOut(duration: 0.22)) {
            screen = .analytics
        }
        onEnterAnalytics?()
    }

    func goToUsage(animated: Bool = true) {
        if showingTrustInfo {
            showingTrustInfo = false
        }
        guard screen != .usage else { return }
        isForward = false
        if animated {
            withAnimation(.easeOut(duration: 0.22)) {
                screen = .usage
            }
        } else {
            screen = .usage
        }
        onLeaveAnalytics?()
    }

    func reset() {
        isForward = false
        showingTrustInfo = false
        isDetached = false
        if screen != .usage {
            screen = .usage
            onLeaveAnalytics?()
        }
    }
}

// MARK: - Analytics Report Store

@MainActor
final class ReportStore: ObservableObject {
    private static let metricKey = "reportMetric"
    private let config: BackendConfig

    @Published var selectedTimeframe: ReportTimeframe {
        didSet {
            hoveredDayIndex = nil
            reconcileToolFilter()
            load(timeframe: selectedTimeframe, force: false)
        }
    }
    @Published var selectedMetric: ReportMetric {
        didSet {
            UserDefaults.standard.set(selectedMetric.rawValue, forKey: Self.metricKey)
        }
    }
    @Published var selectedTool: UsageTool?
    @Published var hoveredDayIndex: Int?
    @Published private(set) var reports: [Int: AnalyticsReport] = [:]
    @Published private(set) var loadingDays: Set<Int> = []
    @Published private(set) var slowLoadDays: Set<Int> = []
    @Published private(set) var errorsByDays: [Int: String] = [:]
    @Published private(set) var actionError: String?

    var onPricesMutated: (() -> Void)?
    var isUsageRefreshing: (() -> Bool)?

    private var generationByDays: [Int: Int] = [:]
    private var pendingReload: [Int: Bool] = [:]
    private var isAnalyticsVisible = false
    private var hasObservedPrices = false
    private var lastObservedPricesMtime: Date?
    private var prefetchTask: Task<Void, Never>?

    init(config: BackendConfig = .standard) {
        self.config = config
        self.selectedTimeframe = .week
        let savedMetric = UserDefaults.standard.string(forKey: Self.metricKey) ?? ""
        self.selectedMetric = ReportMetric(savedValue: savedMetric)
    }

    var currentReport: AnalyticsReport? {
        reports[selectedTimeframe.rawValue]
    }

    var currentError: String? {
        errorsByDays[selectedTimeframe.rawValue]
    }

    var isCurrentLoading: Bool {
        loadingDays.contains(selectedTimeframe.rawValue)
    }

    var isCurrentSlowLoading: Bool {
        slowLoadDays.contains(selectedTimeframe.rawValue)
    }

    private var pricesPath: String {
        currentReport?.pricing?.pricesPath ?? config.pricesPath
    }

    private func currentPricesMtime() -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: pricesPath))?[.modificationDate] as? Date
    }

    private func invalidateAllCaches() {
        prefetchTask?.cancel()
        prefetchTask = nil
        hasObservedPrices = false
        lastObservedPricesMtime = nil
        reports.removeAll()
        errorsByDays.removeAll()
        for tf in ReportTimeframe.allCases {
            generationByDays[tf.rawValue] = (generationByDays[tf.rawValue] ?? 0) + 1
        }
    }

    private func isFresh(_ days: Int, at now: Date = Date()) -> Bool {
        guard let report = reports[days], report.start == localWindowStart(days: days, now: now),
              !report.tools.contains(where: { $0.error != nil }) else { return false }
        return (0..<300).contains(now.timeIntervalSince(report.generatedAt))
    }

    // Start the ordinary report load with the quota refresh's local work.
    // Opening analytics in the meantime joins it, while a manual refresh can
    // still request another scan. No raw log records enter the UI cache.
    @discardableResult
    func prefetchWeek(_ scan: Task<AnalyticsReport, Never>) -> Task<Void, Never> {
        let days = ReportTimeframe.week.rawValue
        let mtime = currentPricesMtime()
        if hasObservedPrices && mtime != lastObservedPricesMtime {
            invalidateAllCaches()
            if isAnalyticsVisible && selectedTimeframe != .week {
                load(timeframe: selectedTimeframe, force: true)
            }
        }
        let generation = generationByDays[days]
        return Task {
            guard generation == generationByDays[days], mtime == currentPricesMtime() else { return }
            let ok = await executeLoad(days: days, isPrefetch: false, weeklyScan: scan)
            if ok && isAnalyticsVisible && selectedTimeframe == .week { schedulePrefetch() }
        }
    }

    func analyticsWillAppear() {
        isAnalyticsVisible = true
        let pricesChanged = hasObservedPrices && currentPricesMtime() != lastObservedPricesMtime
        if pricesChanged { invalidateAllCaches() }
        let days = selectedTimeframe.rawValue
        if isFresh(days) {
            schedulePrefetch()
        } else {
            load(timeframe: selectedTimeframe, force: pricesChanged, prefetchOthers: true)
        }
    }

    func analyticsWillDisappear() {
        isAnalyticsVisible = false
        hoveredDayIndex = nil
        prefetchTask?.cancel()
        prefetchTask = nil
    }

    func checkPricesFileChanged(isAnalyticsVisible: Bool) {
        guard hasObservedPrices else { return }
        let mtime = currentPricesMtime()
        if mtime != lastObservedPricesMtime {
            invalidateAndReloadIfNeeded(isAnalyticsVisible: isAnalyticsVisible)
        }
    }

    func invalidateAndReloadIfNeeded(isAnalyticsVisible: Bool, repriced: AnalyticsReport? = nil) {
        // A catalog sync can finish after a manual refresh. Only substitute
        // recalculated prices for the exact scan used to compute them.
        let week = ReportTimeframe.week.rawValue
        let sameScan = !loadingDays.contains(week) && repriced != nil &&
            repriced?.generatedAt == reports[week]?.generatedAt
        invalidateAllCaches()
        if sameScan, let repriced, repriced.start == localWindowStart(days: week) {
            reports[week] = repriced
            hasObservedPrices = true
            lastObservedPricesMtime = currentPricesMtime()
        }
        if isAnalyticsVisible {
            if isFresh(selectedTimeframe.rawValue) {
                schedulePrefetch()
            } else {
                load(timeframe: selectedTimeframe, force: true, prefetchOthers: true)
            }
        }
    }

    func analyticsDidClose() {
        isAnalyticsVisible = false
        hoveredDayIndex = nil
        prefetchTask?.cancel()
        prefetchTask = nil
        pendingReload.removeAll()
    }

    func footer(at now: Date, fallback: String) -> String {
        if isCurrentLoading { return L10n.text("Updating analytics…", zh: "正在更新统计…") }
        if let err = currentError { return err }
        guard let report = currentReport else { return fallback }
        let minutes = max(0, Int(now.timeIntervalSince(report.generatedAt) / 60))
        return minutes == 0
            ? L10n.text("Updated just now", zh: "刚刚更新")
            : L10n.text("Updated \(minutes) min ago", zh: "\(minutes) 分钟前更新")
    }

    func reloadCurrent() {
        load(timeframe: selectedTimeframe, force: true, prefetchOthers: false)
    }

    func handleKey(_ key: String) -> Bool {
        switch key {
        case "1": selectedTimeframe = .week; return true
        case "2": selectedTimeframe = .month; return true
        case "3": selectedTimeframe = .quarter; return true
        case "r": reloadCurrent(); return true
        default: return false
        }
    }

    func load(timeframe: ReportTimeframe, force: Bool, prefetchOthers: Bool = false) {
        let days = timeframe.rawValue
        if let report = reports[days], report.start != localWindowStart(days: days) {
            reports.removeValue(forKey: days)
        }
        if loadingDays.contains(days) {
            if force {
                pendingReload[days] = (pendingReload[days] ?? false) || prefetchOthers
            }
            return
        }
        if !force && isFresh(days) { return }
        Task {
            let ok = await executeLoad(days: days, isPrefetch: false)
            if ok && prefetchOthers && isAnalyticsVisible {
                schedulePrefetch()
            }
        }
    }

    private func drainPendingReload(for days: Int) {
        guard let pendingPrefetch = pendingReload.removeValue(forKey: days) else { return }
        guard isAnalyticsVisible, let tf = ReportTimeframe(rawValue: days) else { return }
        load(timeframe: tf, force: true, prefetchOthers: pendingPrefetch)
    }

    @discardableResult
    private func executeLoad(
        days: Int, isPrefetch: Bool, weeklyScan: Task<AnalyticsReport, Never>? = nil
    ) async -> Bool {
        if loadingDays.contains(days) { return false }
        let gen = (generationByDays[days] ?? 0) + 1
        generationByDays[days] = gen
        loadingDays.insert(days)
        if !isPrefetch {
            errorsByDays.removeValue(forKey: days)
        }
        let startMtime = currentPricesMtime()

        let slowTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            guard !Task.isCancelled, let self,
                  self.generationByDays[days] == gen,
                  self.loadingDays.contains(days),
                  self.reports[days] == nil else { return }
            self.slowLoadDays.insert(days)
        }

        let loaded: AnalyticsReport
        if let weeklyScan {
            loaded = await weeklyScan.value
        } else {
            loaded = await Task.detached(priority: .utility) { [config] in
                UsageService.fetchAnalyticsReport(days: days, config: config)
            }.value
        }

        slowTask.cancel()
        loadingDays.remove(days)
        slowLoadDays.remove(days)

        let superseded = weeklyScan != nil && loaded.generatedAt < (reports[days]?.generatedAt ?? .distantPast)
        guard generationByDays[days] == gen, loaded.start == localWindowStart(days: days),
              !(isPrefetch && Task.isCancelled), !superseded else {
            if pendingReload[days] != nil {
                drainPendingReload(for: days)
            } else if isAnalyticsVisible && selectedTimeframe.rawValue == days && !isFresh(days) {
                load(timeframe: selectedTimeframe, force: true, prefetchOthers: true)
            }
            return false
        }
        if currentPricesMtime() != startMtime {
            invalidateAllCaches()
            pendingReload.removeValue(forKey: days)
            if isAnalyticsVisible {
                load(timeframe: selectedTimeframe, force: true, prefetchOthers: false)
            }
            return false
        }
        reports[days] = loaded
        errorsByDays.removeValue(forKey: days)
        hasObservedPrices = true
        lastObservedPricesMtime = startMtime
        if days == selectedTimeframe.rawValue {
            reconcileToolFilter()
        }
        if pendingReload[days] != nil {
            drainPendingReload(for: days)
            return false
        }
        return true
    }

    private func schedulePrefetch() {
        guard isAnalyticsVisible else { return }
        prefetchTask?.cancel()
        let activeDays = selectedTimeframe.rawValue
        let others = ReportTimeframe.allCases.filter { $0.rawValue != activeDays }
        prefetchTask = Task { [weak self] in
            var waited = 0
            while let self, !Task.isCancelled, self.isAnalyticsVisible, self.isUsageRefreshing?() == true, waited < 20 {
                try? await Task.sleep(nanoseconds: 500_000_000)
                waited += 1
            }
            for tf in others {
                guard !Task.isCancelled, let self, self.isAnalyticsVisible else { return }
                let days = tf.rawValue
                if self.isFresh(days) { continue }
                if self.loadingDays.contains(days) { continue }
                _ = await self.executeLoad(days: days, isPrefetch: true)
            }
        }
    }

    private func reconcileToolFilter() {
        guard let report = currentReport else { return }
        let visible = report.visibleTools
        if visible.count <= 1 {
            selectedTool = nil
        } else if let current = selectedTool, !visible.contains(current) {
            selectedTool = nil
        }
    }

    func editPrices(for models: [String]) {
        actionError = nil
        let targetPath = pricesPath
        Task {
            do {
                let path = try await Task.detached(priority: .utility) {
                    if models.isEmpty {
                        return try PricingCatalog.ensurePricesFile()
                    }
                    return try PricingCatalog.addPriceStubs(models)
                }.value
                NSWorkspace.shared.open(URL(fileURLWithPath: path.isEmpty ? targetPath : path))
            } catch {
                actionError = error.localizedDescription
                if FileManager.default.fileExists(atPath: targetPath) {
                    NSWorkspace.shared.open(URL(fileURLWithPath: targetPath))
                }
            }
        }
    }

    func ignoreModel(_ model: String) {
        actionError = nil
        Task {
            do {
                _ = try await Task.detached(priority: .utility) {
                    try PricingCatalog.ignoreModels([model])
                }.value
                invalidateAllCaches()
                reloadCurrent()
                onPricesMutated?()
            } catch {
                actionError = error.localizedDescription
            }
        }
    }
}

// MARK: - Settings Store

@MainActor
final class SettingsStore: ObservableObject {
    @Published var retentionSelection: RetentionOption = .forever
    @Published var menuBarMode: MenuBarDisplayMode = .all
    @Published var showAvatars: Bool = true
    @Published var language: AppLanguage = .system
    @Published var notifications: NotificationSettings = NotificationSettings()
    @Published private(set) var dbSizeBytes: Int64 = 0
    @Published private(set) var dbPath: String = BackendConfig.standard.scanDBPath
    @Published private(set) var pricesPath: String = BackendConfig.standard.pricesPath
    @Published private(set) var settingsPath: String = BackendConfig.standard.settingsPath
    @Published private(set) var configErrors: [String] = []
    @Published private(set) var saveError: String?
    @Published private(set) var isLoading = false
    @Published private(set) var hasLoadedOnce = false
    @Published private(set) var isSaving = false
    @Published private(set) var savedFlash = false

    var onSettingsSaved: (() -> Void)?
    var onNotificationsEnabled: (() -> Void)?

    private struct SavedSnapshot: Equatable {
        let retention: Int?
        let menuBarMode: MenuBarDisplayMode
        let showAvatars: Bool
        let language: AppLanguage
        let notifications: NotificationSettings
    }

    private var lastSaved = SavedSnapshot(
        retention: nil,
        menuBarMode: .all,
        showAvatars: true,
        language: .system,
        notifications: NotificationSettings()
    )
    private var inFlight: SavedSnapshot?
    private var lastObservedSettingsMtime: Date?
    private var lastObservedPricesMtime: Date?
    private var needsAnotherSave = false
    private var editGeneration = 0
    private var flashTask: Task<Void, Never>?

    var retentionOptions: [RetentionOption] {
        if RetentionOption.presets.contains(retentionSelection) {
            return RetentionOption.presets
        }
        return RetentionOption.presets + [retentionSelection]
    }

    private func fileMtime(_ path: String) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
    }

    func isShorteningRetention(to option: RetentionOption) -> Bool {
        guard let newDays = option.rawDays else { return false }
        guard let oldDays = lastSaved.retention else { return true }
        return newDays < oldDays
    }

    func load(force: Bool = true) {
        let curSettingsMtime = fileMtime(settingsPath)
        let curPricesMtime = fileMtime(pricesPath)
        if !force && hasLoadedOnce
            && curSettingsMtime == lastObservedSettingsMtime
            && curPricesMtime == lastObservedPricesMtime {
            return
        }
        isLoading = true
        saveError = nil
        let loadGen = editGeneration
        Task {
            let loaded = await Task.detached(priority: .utility) {
                PricingCatalog.loadAppSettings()
            }.value
            pricesPath = loaded.pricesPath
            settingsPath = loaded.settingsPath
            dbPath = loaded.dbPath
            dbSizeBytes = loaded.dbSizeBytes
            configErrors = loaded.errors

            // Drop stale disk values if the user edited a setting or a save is in flight.
            guard loadGen == editGeneration && !isSaving else {
                isLoading = false
                return
            }
            retentionSelection = RetentionOption.from(days: loaded.historyRetentionDays)
            menuBarMode = loaded.menuBarMode
            showAvatars = loaded.showAvatars
            language = loaded.language
            L10n.setLanguage(loaded.language)
            notifications = loaded.notifications

            lastSaved = SavedSnapshot(
                retention: loaded.historyRetentionDays,
                menuBarMode: loaded.menuBarMode,
                showAvatars: loaded.showAvatars,
                language: loaded.language,
                notifications: loaded.notifications
            )
            hasLoadedOnce = true
            lastObservedSettingsMtime = fileMtime(settingsPath)
            lastObservedPricesMtime = fileMtime(pricesPath)
            isLoading = false
        }
    }

    func setRetention(_ option: RetentionOption) {
        guard hasLoadedOnce else { return }
        editGeneration += 1
        retentionSelection = option
        scheduleSave()
    }

    func setMenuBarMode(_ mode: MenuBarDisplayMode) {
        editGeneration += 1
        menuBarMode = mode
        guard hasLoadedOnce else { return }
        scheduleSave()
    }

    func setShowAvatars(_ enabled: Bool) {
        editGeneration += 1
        showAvatars = enabled
        guard hasLoadedOnce else { return }
        scheduleSave()
    }

    func setLanguage(_ lang: AppLanguage) {
        editGeneration += 1
        language = lang
        L10n.setLanguage(lang)
        guard hasLoadedOnce else { return }
        scheduleSave()
    }

    func setNotifications(_ updated: NotificationSettings) {
        editGeneration += 1
        let turningOn = !notifications.enabled && updated.enabled
        notifications = updated
        if turningOn {
            onNotificationsEnabled?()
        }
        guard hasLoadedOnce else { return }
        scheduleSave()
    }

    private func scheduleSave() {
        guard hasLoadedOnce else { return }

        let target = SavedSnapshot(
            retention: retentionSelection.rawDays,
            menuBarMode: menuBarMode,
            showAvatars: showAvatars,
            language: language,
            notifications: notifications
        )
        if isSaving {
            if inFlight == target { return }
            needsAnotherSave = true
            return
        }
        if target == lastSaved { return }

        let patch = SettingsPatch(
            hasRetention: true,
            historyRetentionDays: target.retention,
            menuBarMode: target.menuBarMode,
            showAvatars: target.showAvatars,
            language: target.language,
            notifications: target.notifications
        )

        isSaving = true
        inFlight = target
        saveError = nil
        let analyticsSettingsChanged = target.retention != lastSaved.retention

        Task {
            do {
                _ = try await Task.detached(priority: .utility) {
                    try PricingCatalog.saveSettings(patch)
                }.value
                lastSaved = target
                lastObservedSettingsMtime = fileMtime(settingsPath)
                lastObservedPricesMtime = fileMtime(pricesPath)
                configErrors = []
                showSavedFlash()
                if analyticsSettingsChanged {
                    onSettingsSaved?()
                }
            } catch {
                saveError = error.localizedDescription
            }
            isSaving = false
            inFlight = nil
            if needsAnotherSave {
                needsAnotherSave = false
                scheduleSave()
            }
        }
    }

    private func showSavedFlash() {
        flashTask?.cancel()
        savedFlash = true
        flashTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            guard !Task.isCancelled else { return }
            self?.savedFlash = false
        }
    }

    func openPricesFile() {
        saveError = nil
        let fallbackPath = pricesPath
        Task {
            do {
                let path = try await Task.detached(priority: .utility) {
                    try PricingCatalog.ensurePricesFile()
                }.value
                let target = path.isEmpty ? fallbackPath : path
                NSWorkspace.shared.open(URL(fileURLWithPath: target))
            } catch {
                saveError = error.localizedDescription
                if FileManager.default.fileExists(atPath: fallbackPath) {
                    NSWorkspace.shared.open(URL(fileURLWithPath: fallbackPath))
                }
            }
        }
    }

    func revealDatabase() {
        let url = URL(fileURLWithPath: dbPath)
        if FileManager.default.fileExists(atPath: dbPath) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            NSWorkspace.shared.open(url.deletingLastPathComponent())
        }
    }
}

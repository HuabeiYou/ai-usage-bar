import AppKit
import Charts
import SwiftUI

private struct AnalyticsContentHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct ToolFilterChip: View {
    @Environment(\.appLanguage) private var appLanguage
    let tool: UsageTool
    let isSelected: Bool
    let isDimmed: Bool
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        let lang = appLanguage.resolved
        Button(action: action) {
            HStack(spacing: 4) {
                Circle()
                    .fill(tool.brandColor)
                    .frame(width: 6, height: 6)
                Text(tool.filterLabel)
                    .font(.caption2.weight(isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? .primary : .secondary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .background(
                Capsule()
                    .fill(
                        isSelected
                            ? tool.brandColor.opacity(0.16)
                            : (isHovering ? Color.primary.opacity(0.06) : Color.clear)
                    )
            )
            .overlay(
                Capsule()
                    .strokeBorder(
                        isSelected
                            ? tool.brandColor.opacity(0.55)
                            : Color.primary.opacity(isHovering ? 0.16 : 0.08),
                        lineWidth: isSelected ? 1 : 0.75
                    )
            )
            .opacity(isDimmed && !isHovering ? 0.52 : 1.0)
            .animation(.easeOut(duration: 0.14), value: isHovering)
            .animation(.easeOut(duration: 0.14), value: isSelected)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .pointingHandCursor { isHovering = $0 }
        .help(
            isSelected
                ? L10n.text("Showing \(tool.name) · click for All", zh: "仅显示 \(tool.name) · 点击查看全部", lang: lang)
                : L10n.text("Filter to \(tool.name)", zh: "筛选 \(tool.name)", lang: lang)
        )
        .accessibilityLabel(
            isSelected
                ? L10n.text("Showing \(tool.name), click to show all", zh: "仅显示 \(tool.name)，点击查看全部", lang: lang)
                : L10n.text("Filter to \(tool.name)", zh: "筛选 \(tool.name)", lang: lang)
        )
    }
}

private struct ReportBarPoint: Identifiable {
    let id: String
    let dayIndex: Int
    let date: Date
    let tool: UsageTool
    let value: Double

    var barStyle: AnyShapeStyle {
        // Keep short Antigravity segments from looking like two stacked series.
        if tool == .agy { return AnyShapeStyle(tool.brandColor) }
        return AnyShapeStyle(LinearGradient(colors: tool.barGradientColors, startPoint: .bottom, endPoint: .top))
    }
}

private struct ReportCachePoint: Identifiable {
    let id: String
    let series: String
    let dayIndex: Int
    let date: Date
    let tool: UsageTool
    let pct: Double
    let isIsolated: Bool
}

private struct ReportModelRow: Identifiable {
    let id: String
    let model: String
    let tool: UsageTool
    let tokens: Int
    let cacheHitPct: Double?
    let usd: Double?
    let share: Double
    var missingPrice: Bool { usd == nil && model != PricingCatalog.unknownAgyModel }
}

struct AnalyticsPane: View {
    @Environment(\.appLanguage) private var appLanguage
    @ObservedObject var store: ReportStore
    @ObservedObject var usageStore: UsageStore
    let availableScreenHeight: CGFloat
    let showAvatars: Bool
    let onUpdateCatalog: () -> Void

    @State private var showAllModels = false
    @State private var contentHeight: CGFloat = 0
    @State private var isAllHovering = false

    private var report: AnalyticsReport? { store.currentReport }

    private var visibleTools: [UsageTool] {
        report?.visibleTools ?? usageStore.report?.visibleTools ?? UsageTool.allCases
    }

    private var activeTint: [Color] {
        if let selected = store.selectedTool {
            return [selected.brandColor]
        }
        let colors = visibleTools.map(\.brandColor)
        return colors.isEmpty ? [Color.accentColor] : colors
    }

    private var activeStrokeGradient: [Color]? {
        guard let selected = store.selectedTool else { return nil }
        return [selected.brandColor.opacity(0.28), selected.brandColor.opacity(0.08)]
    }

    private var maxScrollHeight: CGFloat {
        max(160, min(470, availableScreenHeight - 255))
    }

    private var scrollViewportHeight: CGFloat {
        if contentHeight > 1 {
            return min(max(contentHeight, min(200, maxScrollHeight)), maxScrollHeight)
        }
        return min(420, maxScrollHeight)
    }

    private var activeToolReports: [AnalyticsToolReport] {
        guard let report else { return [] }
        if let chosen = store.selectedTool, visibleTools.contains(chosen), let tr = report[chosen] {
            return [tr]
        }
        return visibleTools.compactMap { report[$0] }
    }

    private var dates: [Date] {
        report?.parsedDates ?? []
    }

    private var totalUsd: Double {
        activeToolReports.reduce(0) { $0 + $1.usd }
    }

    private var totalTokens: Int {
        activeToolReports.reduce(0) { $0 + $1.tokens }
    }

    private var totalInputTokens: Int {
        activeToolReports.reduce(0) { $0 + $1.inputTokens }
    }

    private var totalCacheReadTokens: Int {
        activeToolReports.reduce(0) { $0 + $1.cacheReadTokens }
    }

    private var overallCacheHitPct: Double? {
        totalInputTokens > 0 ? (Double(totalCacheReadTokens) / Double(totalInputTokens) * 100.0) : nil
    }

    private var barPoints: [ReportBarPoint] {
        guard !dates.isEmpty else { return [] }
        var points: [ReportBarPoint] = []
        let ordered = activeToolReports
        for idx in dates.indices {
            let date = dates[idx]
            for tr in ordered {
                let val: Double
                switch store.selectedMetric {
                case .apiValue: val = tr.daily.usd[idx]
                case .tokens: val = Double(tr.daily.tokens[idx])
                case .cacheHit: val = 0
                }
                points.append(ReportBarPoint(
                    id: "\(tr.tool.rawValue)-\(idx)",
                    dayIndex: idx,
                    date: date,
                    tool: tr.tool,
                    value: val
                ))
            }
        }
        return points
    }

    private var cachePoints: [ReportCachePoint] {
        guard !dates.isEmpty else { return [] }
        var points: [ReportCachePoint] = []
        for tr in activeToolReports {
            var seg = 0
            var runIndices: [Int] = []
            func flushRun() {
                guard !runIndices.isEmpty else { return }
                seg += 1
                let isolated = runIndices.count == 1
                let seriesId = "\(tr.tool.rawValue)-\(seg)"
                for idx in runIndices {
                    let inp = tr.daily.inputTokens[idx]
                    let cr = tr.daily.cacheReadTokens[idx]
                    let pct = Double(cr) / Double(inp) * 100.0
                    points.append(ReportCachePoint(
                        id: "\(tr.tool.rawValue)-\(idx)",
                        series: seriesId,
                        dayIndex: idx,
                        date: dates[idx],
                        tool: tr.tool,
                        pct: min(100.0, max(0.0, pct)),
                        isIsolated: isolated
                    ))
                }
                runIndices.removeAll(keepingCapacity: true)
            }
            for idx in dates.indices {
                if tr.daily.inputTokens[idx] > 0 {
                    runIndices.append(idx)
                } else {
                    flushRun()
                }
            }
            flushRun()
        }
        return points
    }

    private var modelRows: [ReportModelRow] {
        let modelSum = activeToolReports.reduce(0.0) { acc, tr in
            acc + tr.models.reduce(0.0) { $0 + $1.usd }
        }
        let denom = max(totalUsd, modelSum, 0.0001)
        var priced: [ReportModelRow] = []
        var unpriced: [ReportModelRow] = []
        for tr in activeToolReports {
            for m in tr.models {
                priced.append(ReportModelRow(
                    id: "p-\(tr.tool.rawValue)-\(m.model)",
                    model: m.model,
                    tool: tr.tool,
                    tokens: m.tokens,
                    cacheHitPct: m.cacheHitPct,
                    usd: m.usd,
                    share: (totalUsd > 0 || modelSum > 0) ? (m.usd / denom) : 0
                ))
            }
            for u in tr.unpriced {
                unpriced.append(ReportModelRow(
                    id: "u-\(tr.tool.rawValue)-\(u.model)",
                    model: u.model,
                    tool: tr.tool,
                    tokens: u.tokens,
                    cacheHitPct: nil,
                    usd: nil,
                    share: 0
                ))
            }
        }
        if store.selectedMetric == .tokens {
            return (priced + unpriced).sorted { $0.tokens > $1.tokens }
        }
        priced.sort { ($0.usd ?? 0) > ($1.usd ?? 0) }
        unpriced.sort { $0.tokens > $1.tokens }
        return priced + unpriced
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            headerSection

            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 8) {
                    if let error = store.currentError, report == nil {
                        errorPlaceholder(error)
                    } else if let report {
                        if !report.hasAnyUsage {
                            emptyStateView(days: report.days)
                        } else {
                            kpiGrid(days: report.days)
                            chartCard(report: report)
                            modelsCard
                        }
                        metaSection(report: report)
                    } else {
                        loadingPlaceholder
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    GeometryReader { geo in
                        Color.clear.preference(key: AnalyticsContentHeightKey.self, value: geo.size.height)
                    }
                )
            }
            .frame(height: scrollViewportHeight)
            .onPreferenceChange(AnalyticsContentHeightKey.self) { height in
                if height > 1, abs(height - contentHeight) > 0.5 {
                    contentHeight = height
                }
            }
        }
    }

    private var headerSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 6) {
                if visibleTools.count == 1, let only = visibleTools.first {
                    Circle()
                        .fill(only.brandColor)
                        .frame(width: 6, height: 6)
                    Text(only.name)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    Text("·")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }

                Text(dateRangeSubtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                Spacer(minLength: 4)

                if store.isCurrentLoading && report != nil {
                    ProgressView()
                        .controlSize(.mini)
                }

                GlassSegmentedControl(
                    options: ReportTimeframe.allCases,
                    selection: $store.selectedTimeframe,
                    label: \.shortLabel,
                    font: .caption2,
                    verticalPadding: 3,
                    horizontalPadding: 4,
                    cornerRadius: 8
                )
                .frame(width: 134)
            }

            if visibleTools.count >= 2 {
                HStack(spacing: 4) {
                    let isAllSelected = store.selectedTool == nil
                    Button {
                        store.selectedTool = nil
                    } label: {
                        Text(L10n.text("All", zh: "全部", lang: appLanguage.resolved))
                            .font(.caption2.weight(isAllSelected ? .semibold : .medium))
                            .foregroundStyle(isAllSelected ? .primary : .secondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(
                                Capsule()
                                    .fill(isAllSelected ? AnyShapeStyle(.fill.tertiary) : AnyShapeStyle(isAllHovering ? Color.primary.opacity(0.06) : Color.clear))
                            )
                            .overlay(
                                Capsule()
                                    .strokeBorder(
                                        Color.primary.opacity(isAllSelected ? 0.20 : (isAllHovering ? 0.16 : 0.08)),
                                        lineWidth: isAllSelected ? 1 : 0.75
                                    )
                            )
                    }
                    .buttonStyle(.plain)
                    .pointingHandCursor { isAllHovering = $0 }
                    .help(L10n.text("Show all tools", zh: "显示全部工具", lang: appLanguage.resolved))

                    ForEach(visibleTools, id: \.self) { tool in
                        let isSelected = store.selectedTool == tool
                        let isDimmed = store.selectedTool != nil && !isSelected
                        ToolFilterChip(
                            tool: tool,
                            isSelected: isSelected,
                            isDimmed: isDimmed
                        ) {
                            store.selectedTool = isSelected ? nil : tool
                        }
                    }
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(.horizontal, 2)
    }

    private var dateRangeSubtitle: String {
        let lang = appLanguage.resolved
        guard let first = dates.first, let last = dates.last else {
            return L10n.text("Local session logs", zh: "本地会话日志", lang: lang)
        }
        return "\(L10n.formatMonthDay(first, lang: lang)) – \(L10n.formatMonthDay(last, lang: lang))"
    }

    private func kpiGrid(days: Int) -> some View {
        let lang = appLanguage.resolved
        let spacing: CGFloat = 8
        let columns = Array(repeating: GridItem(.flexible(), spacing: spacing), count: 3)
        let dailyUsd = totalUsd / Double(max(1, days))
        let showPriceWarning = activeToolReports.contains(where: \.hasPriceWarning)
        let unnamedTokens = activeToolReports.reduce(0) { $0 + $1.unnamedTokens }
        let price = "\(showPriceWarning ? "≥" : "")\(formatUSD(totalUsd, exact: true))"
        let priceSummary = L10n.text(
            "\(price) total · \(formatUSD(dailyUsd, exact: true))/day",
            zh: "总计 \(price) · 日均 \(formatUSD(dailyUsd, exact: true))",
            lang: lang
        )
        let dailyTokens = Int((Double(totalTokens) / Double(max(1, days))).rounded())
        let outputTokens = totalTokens - totalInputTokens
        let perDayUnit = L10n.text("/d", zh: "/天", lang: lang)
        return LazyVGrid(columns: columns, spacing: spacing) {
            kpiCard(
                label: L10n.text("API value", zh: "API 价值", lang: lang),
                value: "\(showPriceWarning ? "≥" : "")\(formatCompactUSD(totalUsd))",
                valueColor: showPriceWarning ? Color(nsColor: .systemOrange) : .primary,
                showWarning: showPriceWarning,
                subline: "\(formatCompactUSD(dailyUsd))\(perDayUnit)",
                tooltip: L10n.apiValueHelp(priceSummary, unnamedTokens: unnamedTokens, lang: lang)
            )
            kpiCard(
                label: L10n.text("Tokens", zh: "Token 数", lang: lang),
                value: formatCompactCount(totalTokens),
                valueColor: .primary,
                showWarning: false,
                subline: "\(formatCompactCount(dailyTokens))\(perDayUnit)",
                tooltip: L10n.text(
                    "\(totalTokens.formatted()) tokens · \(dailyTokens.formatted())/day\n\(totalInputTokens.formatted()) input (including cache) · \(outputTokens.formatted()) output",
                    zh: "共 \(totalTokens.formatted()) 个 token · 日均 \(dailyTokens.formatted()) 个\n输入 \(totalInputTokens.formatted())（含缓存）· 输出 \(outputTokens.formatted())",
                    lang: lang
                )
            )
            kpiCard(
                label: L10n.text("Cache hit", zh: "缓存命中", lang: lang),
                value: overallCacheHitPct.map { formatCachePct($0) } ?? "—",
                valueColor: .primary,
                showWarning: false,
                subline: totalInputTokens > 0
                    ? L10n.text("\(formatCompactCount(totalCacheReadTokens)) cached", zh: "已缓存 \(formatCompactCount(totalCacheReadTokens))", lang: lang)
                    : L10n.text("No input", zh: "无输入", lang: lang),
                tooltip: totalInputTokens > 0
                    ? L10n.text(
                        "\(formatCompactCount(totalCacheReadTokens)) cached of \(formatCompactCount(totalInputTokens)) input tokens",
                        zh: "已缓存 \(formatCompactCount(totalCacheReadTokens)) / 共 \(formatCompactCount(totalInputTokens)) 输入 token",
                        lang: lang
                    )
                    : L10n.text("No input tokens logged", zh: "暂无输入 token 记录", lang: lang)
            )
        }
    }

    private func kpiCard(
        label: String,
        value: String,
        valueColor: Color,
        showWarning: Bool,
        subline: String,
        tooltip: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 3) {
                Text(label)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if showWarning {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 8.5))
                        .foregroundStyle(Color(nsColor: .systemOrange))
                }
            }
            Text(value)
                .font(.system(size: 16.5, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(valueColor)
                .contentTransition(.numericText())
                .lineLimit(1)
                .minimumScaleFactor(0.72)
            Text(subline)
                .font(.system(size: 10, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 8)
        .padding(.vertical, 8)
        .glassCard(
            tint: activeTint,
            cornerRadius: 12,
            strokeGradient: activeStrokeGradient,
            strokeOpacity: 0.09
        )
        .help(tooltip)
    }

    private func chartCard(report: AnalyticsReport) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            GlassSegmentedControl(
                options: ReportMetric.allCases,
                selection: $store.selectedMetric,
                label: \.label,
                font: .caption,
                verticalPadding: 4,
                cornerRadius: 9
            )

            if visibleTools.count >= 2 && store.selectedTool == nil {
                legendChips
            }

            chartBody(report: report)
                .frame(height: 176)
                .id("\(report.days)-\(store.selectedMetric.rawValue)")
                .transition(.opacity)
        }
        .padding(10)
        .glassCard(
            tint: activeTint,
            cornerRadius: 14,
            strokeGradient: activeStrokeGradient,
            strokeOpacity: 0.09
        )
    }

    private var legendChips: some View {
        HStack(spacing: 9) {
            ForEach(activeToolReports, id: \.tool) { tr in
                HStack(spacing: 4) {
                    Circle()
                        .fill(tr.tool.brandColor)
                        .frame(width: 6, height: 6)
                    Text(tr.tool.shortName)
                        .fontWeight(.medium)
                    Text(chipMetricText(for: tr))
                        .monospacedDigit()
                        .minimumScaleFactor(0.85)
                        .foregroundStyle(.secondary)
                }
                .font(.system(size: 10.5, design: .rounded))
                .lineLimit(1)
                .help(chipTooltip(for: tr))
            }
            Spacer(minLength: 0)
        }
    }

    private func chipMetricText(for tr: AnalyticsToolReport) -> String {
        switch store.selectedMetric {
        case .apiValue:
            let share = totalUsd > 0 ? Int((tr.usd / totalUsd * 100).rounded()) : 0
            return "\(tr.hasPriceWarning ? "≥" : "")\(formatCompactUSD(tr.usd)) (\(share)%)"
        case .tokens:
            let share = totalTokens > 0 ? Int((Double(tr.tokens) / Double(totalTokens) * 100).rounded()) : 0
            return "\(formatCompactCount(tr.tokens)) (\(share)%)"
        case .cacheHit:
            return tr.cacheHitPct.map { formatCachePct($0) } ?? "—"
        }
    }

    private func chipTooltip(for tr: AnalyticsToolReport) -> String {
        let lang = appLanguage.resolved
        var parts = ["\(tr.tool.name): \(tr.hasPriceWarning ? "≥" : "")\(formatUSD(tr.usd, exact: true))"]
        parts.append(L10n.text("\(tr.tokens.formatted()) tokens", zh: "\(tr.tokens.formatted()) 个 token", lang: lang))
        if let hit = tr.cacheHitPct {
            parts.append(L10n.text("\(formatCachePct(hit)) cache", zh: "缓存 \(formatCachePct(hit))", lang: lang))
        }
        return L10n.apiValueHelp(parts.joined(separator: " · "), unnamedTokens: tr.unnamedTokens, lang: lang)
    }

    private func cacheYScale(for points: [ReportCachePoint]) -> (domain: ClosedRange<Double>, ticks: [Double]) {
        guard let minP = points.map(\.pct).min(),
              let maxP = points.map(\.pct).max() else {
            return (0...100, [0, 25, 50, 75, 100])
        }
        let upper: Double = maxP >= 94 ? 100 : min(100, ceil((maxP + 2) / 5) * 5)
        let paddedMin = max(0, minP - max(1.0, (upper - minP) * 0.15))
        if paddedMin >= 94 && upper == 100 {
            return (94...100, [94, 96, 98, 100])
        }
        if paddedMin >= 90 && upper == 100 {
            return (90...100, [90, 95, 100])
        }
        let approxSpan = max(10, upper - paddedMin)
        let step: Double
        if approxSpan <= 15 {
            step = 5
        } else if approxSpan <= 35 {
            step = 10
        } else if approxSpan <= 60 {
            step = 15
        } else {
            step = 25
        }
        let lower = max(0, floor(paddedMin / step) * step)
        var ticks: [Double] = []
        var value = lower
        while value <= upper + 0.001 {
            ticks.append(value)
            value += step
        }
        if let last = ticks.last, abs(last - upper) > 0.001 {
            ticks.append(upper)
        }
        return (lower...upper, ticks)
    }

    private func chartBody(report: AnalyticsReport) -> some View {
        let dayStride: Int = switch report.days {
        case ...10: 1
        case ...45: 7
        default: 15
        }
        let barRatio: CGFloat = switch report.days {
        case ...10: 0.56
        case ...45: 0.68
        default: 0.80
        }
        let barCornerRadius: CGFloat = switch report.days {
        case ...10: 3
        case ...45: 2
        default: 1
        }
        let calendar = Calendar.current
        let cPoints = store.selectedMetric == .cacheHit ? cachePoints : []
        let cScale = cacheYScale(for: cPoints)

        let baseChart = Chart {
            if let idx = store.hoveredDayIndex, dates.indices.contains(idx) {
                let hoveredDate = dates[idx]
                RectangleMark(x: .value("Day", hoveredDate, unit: .day))
                    .foregroundStyle(Color.primary.opacity(0.05))
                RuleMark(x: .value("Day", hoveredDate, unit: .day))
                    .lineStyle(StrokeStyle(lineWidth: 1))
                    .foregroundStyle(Color.primary.opacity(0.18))
            }

            if store.selectedMetric == .cacheHit {
                let singleTool = activeToolReports.count == 1
                ForEach(cPoints) { pt in
                    if singleTool {
                        AreaMark(
                            x: .value("Day", pt.date, unit: .day),
                            yStart: .value("Base", cScale.domain.lowerBound),
                            yEnd: .value("Cache", pt.pct),
                            series: .value("Series", pt.series)
                        )
                        .interpolationMethod(.monotone)
                        .foregroundStyle(
                            LinearGradient(
                                colors: [pt.tool.brandColor.opacity(0.18), pt.tool.brandColor.opacity(0.0)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                    }
                    LineMark(
                        x: .value("Day", pt.date, unit: .day),
                        y: .value("Cache", pt.pct),
                        series: .value("Series", pt.series)
                    )
                    .interpolationMethod(.monotone)
                    .lineStyle(StrokeStyle(lineWidth: 1.8))
                    .foregroundStyle(pt.tool.brandColor)

                    if pt.isIsolated || report.days <= 7 || store.hoveredDayIndex == pt.dayIndex {
                        PointMark(
                            x: .value("Day", pt.date, unit: .day),
                            y: .value("Cache", pt.pct)
                        )
                        .symbolSize(store.hoveredDayIndex == pt.dayIndex ? 40 : 24)
                        .foregroundStyle(pt.tool.brandColor)
                    }
                }
            } else {
                ForEach(barPoints) { pt in
                    let isToday = calendar.isDateInToday(pt.date)
                    let baseOpacity: Double = isToday ? 1.0 : 0.80
                    let barOpacity: Double = store.hoveredDayIndex == nil
                        ? baseOpacity
                        : (store.hoveredDayIndex == pt.dayIndex ? 1.0 : 0.38)
                    BarMark(
                        x: .value("Day", pt.date, unit: .day),
                        y: .value(store.selectedMetric.label, pt.value),
                        width: .ratio(barRatio)
                    )
                    .foregroundStyle(pt.barStyle)
                    .opacity(barOpacity)
                    .cornerRadius(barCornerRadius)
                }
            }
        }
        .transaction { $0.animation = nil }
        .chartLegend(.hidden)
        .chartXAxis {
            let lang = appLanguage.resolved
            AxisMarks(values: .stride(by: .day, count: dayStride)) { value in
                // Center the interior weeks so longer dates leave room for the last label.
                let anchor: UnitPoint? = report.days != 30 || value.index == 0
                    ? nil : (value.index == value.count - 1 ? .topTrailing : .top)
                AxisValueLabel(anchor: anchor) {
                    if let d = value.as(Date.self) {
                        if report.days <= 7 {
                            Text(L10n.formatWeekday(d, lang: lang))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        } else {
                            Text(L10n.formatMonthDay(d, lang: lang))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .chartYAxis {
            if store.selectedMetric == .cacheHit {
                AxisMarks(position: .leading, values: cScale.ticks) { value in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [2, 3]))
                        .foregroundStyle(Color.primary.opacity(0.10))
                    AxisValueLabel {
                        if let num = value.as(Double.self) {
                            Text(formatAxisValue(num))
                                .font(.caption2)
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            } else {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { value in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [2, 3]))
                        .foregroundStyle(Color.primary.opacity(0.10))
                    AxisValueLabel {
                        if let num = value.as(Double.self) {
                            Text(formatAxisValue(num))
                                .font(.caption2)
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .chartOverlay { proxy in
            GeometryReader { geo in
                let plotRect = proxy.plotFrame.map { geo[$0] } ?? .zero
                ZStack(alignment: .topLeading) {
                    Rectangle()
                        .fill(.clear)
                        .contentShape(Rectangle())
                        .onContinuousHover { phase in
                            switch phase {
                            case .active(let location):
                                guard plotRect.width > 0, !dates.isEmpty else { return }
                                let relX = location.x - plotRect.minX
                                guard relX >= 0, relX <= plotRect.width else {
                                    if store.hoveredDayIndex != nil { store.hoveredDayIndex = nil }
                                    return
                                }
                                let snapped: Int
                                if let hoveredDate = proxy.value(atX: relX, as: Date.self) {
                                    let dayStart = Calendar.current.startOfDay(for: hoveredDate)
                                    if let first = dates.first {
                                        let delta = Calendar.current.dateComponents([.day], from: first, to: dayStart).day ?? 0
                                        snapped = min(max(0, delta), dates.count - 1)
                                    } else {
                                        snapped = 0
                                    }
                                } else {
                                    let frac = relX / plotRect.width
                                    snapped = min(max(0, Int(frac * Double(dates.count))), dates.count - 1)
                                }
                                if store.hoveredDayIndex != snapped {
                                    store.hoveredDayIndex = snapped
                                }
                            case .ended:
                                if store.hoveredDayIndex != nil {
                                    store.hoveredDayIndex = nil
                                }
                            }
                        }

                    if let idx = store.hoveredDayIndex, dates.indices.contains(idx), plotRect.width > 0 {
                        let barX = (proxy.position(forX: dates[idx]) ?? 0) + plotRect.minX
                        let calloutWidth: CGFloat = store.selectedMetric == .cacheHit ? 188 : 212
                        let placeLeft = (barX + calloutWidth + 12) > plotRect.maxX
                        let xPos = placeLeft
                            ? max(plotRect.minX + 2, barX - calloutWidth - 8)
                            : min(plotRect.maxX - calloutWidth - 2, barX + 8)
                        dayCallout(dayIndex: idx)
                            .frame(width: calloutWidth)
                            .offset(x: xPos, y: plotRect.minY + 4)
                            .allowsHitTesting(false)
                    }
                }
            }
        }

        return Group {
            if let firstDate = dates.first,
               let lastDate = dates.last,
               let endDate = Calendar.current.date(byAdding: .day, value: 1, to: lastDate) {
                if store.selectedMetric == .cacheHit {
                    baseChart
                        .chartXScale(domain: firstDate...endDate)
                        .chartYScale(domain: cScale.domain)
                } else {
                    baseChart
                        .chartXScale(domain: firstDate...endDate)
                        .chartYScale(domain: .automatic(includesZero: true))
                }
            } else if store.selectedMetric == .cacheHit {
                baseChart.chartYScale(domain: cScale.domain)
            } else {
                baseChart.chartYScale(domain: .automatic(includesZero: true))
            }
        }
    }

    private func dayCallout(dayIndex: Int) -> some View {
        let lang = appLanguage.resolved
        let date = dates[dayIndex]
        let isToday = Calendar.current.isDateInToday(date)
        let title = L10n.formatWeekdayMonthDay(date, lang: lang)
            + (isToday ? L10n.text(" · so far", zh: " · 截至目前", lang: lang) : "")
        let dayUnpriced = activeToolReports.contains { $0.daily.missingPriceRequests[dayIndex] > 0 }
        let unnamedTokens = activeToolReports.reduce(0) { $0 + $1.daily.unnamedTokens[dayIndex] }
        let dayTokens = activeToolReports.reduce(0) { $0 + $1.daily.tokens[dayIndex] }

        return VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.caption.weight(.semibold))
                .lineLimit(1)

            if dayTokens == 0 {
                Text(L10n.text("No usage", zh: "无用量", lang: lang))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(activeToolReports, id: \.tool) { tr in
                    let tTokens = tr.daily.tokens[dayIndex]
                    let tUsd = tr.daily.usd[dayIndex]
                    let tIn = tr.daily.inputTokens[dayIndex]
                    let tCr = tr.daily.cacheReadTokens[dayIndex]
                    let tUnp = tr.daily.missingPriceRequests[dayIndex] > 0
                    HStack(spacing: 5) {
                        Circle()
                            .fill(tr.tool.brandColor)
                            .frame(width: 6, height: 6)
                        Text(tr.tool.name)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        Text(formatCalloutValue(usd: tUsd, tokens: tTokens, inp: tIn, cr: tCr, lowerBound: tUnp))
                            .monospacedDigit()
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                            .foregroundStyle(tUnp && store.selectedMetric == .apiValue ? Color(nsColor: .systemOrange) : .primary)
                    }
                    .font(.caption2)
                }

                if activeToolReports.count >= 2 {
                    Divider()
                    let sumUsd = activeToolReports.reduce(0.0) { $0 + $1.daily.usd[dayIndex] }
                    let sumIn = activeToolReports.reduce(0) { $0 + $1.daily.inputTokens[dayIndex] }
                    let sumCr = activeToolReports.reduce(0) { $0 + $1.daily.cacheReadTokens[dayIndex] }
                    HStack(spacing: 5) {
                        Text(
                            store.selectedMetric == .cacheHit
                                ? L10n.text("Weighted avg", zh: "加权平均", lang: lang)
                                : L10n.text("Total", zh: "合计", lang: lang)
                        )
                            .fontWeight(.semibold)
                        Spacer(minLength: 4)
                        Text(formatCalloutValue(usd: sumUsd, tokens: dayTokens, inp: sumIn, cr: sumCr, lowerBound: dayUnpriced))
                            .fontWeight(.semibold)
                            .monospacedDigit()
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                            .foregroundStyle(dayUnpriced && store.selectedMetric == .apiValue ? Color(nsColor: .systemOrange) : .primary)
                    }
                    .font(.caption2)
                }
                if store.selectedMetric == .apiValue && unnamedTokens > 0 {
                    Text(L10n.text(
                        "Antigravity omitted the model name.\n\(unnamedTokens.formatted()) tokens excluded.",
                        zh: "Antigravity 未记录模型名\n\(unnamedTokens.formatted()) 个 token 未计价",
                        lang: lang
                    ))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(9)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(.regularMaterial)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
        )
        .shadow(color: Color.black.opacity(0.12), radius: 6, y: 2)
    }

    private func formatCalloutValue(usd: Double, tokens: Int, inp: Int, cr: Int, lowerBound: Bool) -> String {
        switch store.selectedMetric {
        case .apiValue:
            return "\(lowerBound ? "≥" : "")\(formatUSD(usd, exact: true))"
        case .tokens:
            return tokens.formatted()
        case .cacheHit:
            return inp > 0 ? formatCachePct(Double(cr) / Double(inp) * 100.0) : "—"
        }
    }

    private func formatAxisValue(_ num: Double) -> String {
        switch store.selectedMetric {
        case .apiValue: formatCompactUSD(num)
        case .tokens: formatCompactCount(Int(num.rounded()))
        case .cacheHit: "\(Int(num.rounded()))%"
        }
    }

    private var modelsCard: some View {
        let lang = appLanguage.resolved
        let rows = modelRows
        let showToolDot = activeToolReports.count >= 2
        let visibleRows = showAllModels ? rows : Array(rows.prefix(5))

        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(L10n.text("Models", zh: "模型明细", lang: lang))
                    .font(.caption.weight(.semibold))
                Spacer()
                if rows.count > 5 {
                    Button(
                        showAllModels
                            ? L10n.text("Show top 5", zh: "仅看前 5 项", lang: lang)
                            : L10n.text("Show all (\(rows.count))", zh: "展开全部 (\(rows.count))", lang: lang)
                    ) {
                        showAllModels.toggle()
                    }
                    .buttonStyle(.plain)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .pointingHandCursor()
                }
            }

            if rows.isEmpty {
                Text(L10n.text("No models logged in this period.", zh: "该时间段内暂无模型调用记录。", lang: lang))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 6) {
                    GridRow {
                        Text(L10n.text("Model", zh: "模型", lang: lang))
                        Text(L10n.text("Tokens", zh: "Token 数", lang: lang))
                            .gridColumnAlignment(.trailing)
                        Text(L10n.text("Cache", zh: "缓存", lang: lang))
                            .gridColumnAlignment(.trailing)
                        Text(L10n.text("Value", zh: "价值", lang: lang))
                            .gridColumnAlignment(.trailing)
                    }
                    .font(.system(size: 10, weight: .medium, design: .rounded))
                    .foregroundStyle(.secondary)

                    Divider()

                    ForEach(visibleRows) { row in
                        let sharePct = Int((row.share * 100).rounded())
                        let modelName = row.model == PricingCatalog.unknownAgyModel
                            ? L10n.text("Unknown model", zh: "未记录模型", lang: lang) : row.model
                        let rowHelp = if row.model == PricingCatalog.unknownAgyModel {
                            L10n.apiValueHelp(modelName, unnamedTokens: row.tokens, lang: lang)
                        } else if row.missingPrice {
                            L10n.text(
                                "\(modelName) (\(row.tool.name)) · \(row.tokens.formatted()) tokens · unpriced (right-click to ignore)",
                                zh: "\(modelName)（\(row.tool.name)）· \(row.tokens.formatted()) 个 token · 未定价（右键可忽略）",
                                lang: lang
                            )
                        } else {
                            L10n.text(
                                "\(modelName) (\(row.tool.name)) · \(row.tokens.formatted()) tokens · \(formatUSD(row.usd ?? 0, exact: true)) (\(sharePct)%)",
                                zh: "\(modelName)（\(row.tool.name)）· \(row.tokens.formatted()) 个 token · \(formatUSD(row.usd ?? 0, exact: true))（\(sharePct)%）",
                                lang: lang
                            )
                        }
                        GridRow {
                            HStack(spacing: 5) {
                                if row.missingPrice {
                                    Image(systemName: "exclamationmark.triangle.fill")
                                        .font(.system(size: 9))
                                        .foregroundStyle(Color(nsColor: .systemOrange))
                                } else if showToolDot {
                                    Circle()
                                        .fill(row.tool.brandColor)
                                        .frame(width: 6, height: 6)
                                }
                                Text(modelName)
                                    .font(.system(.caption, design: .monospaced))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)

                            Text(formatCompactCount(row.tokens))
                                .font(.caption)
                                .monospacedDigit()
                                .lineLimit(1)
                                .foregroundStyle(.secondary)

                            Text(row.cacheHitPct.map { formatCachePct($0) } ?? "—")
                                .font(.caption)
                                .monospacedDigit()
                                .foregroundStyle(.secondary)

                            if let usd = row.usd {
                                Text(formatUSD(usd, exact: usd < 100))
                                    .font(.caption.weight(.medium))
                                    .monospacedDigit()
                            } else if row.missingPrice {
                                Text(L10n.text("unpriced", zh: "未定价", lang: lang))
                                    .font(.caption2)
                                    .foregroundStyle(Color(nsColor: .systemOrange))
                            } else {
                                Text("—").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .help(rowHelp)
                        .contextMenu {
                            if row.missingPrice {
                                Button(L10n.text("Ignore \"\(modelName)\"", zh: "忽略“\(modelName)”", lang: lang)) {
                                    store.ignoreModel(row.model)
                                }
                            }
                        }
                    }
                }
            }
        }
        .padding(10)
        .glassCard(
            tint: activeTint,
            cornerRadius: 14,
            strokeGradient: activeStrokeGradient,
            strokeOpacity: 0.09
        )
    }

    private func historyCoverageLine(report: AnalyticsReport) -> String? {
        let lang = appLanguage.resolved
        guard let windowStart = dates.first else { return nil }
        let items: [(UsageTool, Date)] = activeToolReports.compactMap { tr in
            guard let raw = tr.earliestDate, let d = parseLocalYMD(raw) else { return nil }
            return (tr.tool, d)
        }
        guard items.contains(where: { $0.1 > windowStart }) else { return nil }
        let parts = items.map { tool, date in
            let dateStr = L10n.formatMonthDay(date, lang: lang)
            return activeToolReports.count == 1
                ? dateStr
                : "\(tool.shortName) \(dateStr)"
        }
        return L10n.text("Local history since: ", zh: "本地记录起始：", lang: lang) + parts.joined(separator: " · ")
    }

    private func metaSection(report: AnalyticsReport) -> some View {
        let lang = appLanguage.resolved
        let notice = UnpricedNotice(
            items: activeToolReports.flatMap { tr in tr.unpriced.filter(\.hasModelName).map { (tr.tool, $0) } },
            lang: lang
        )
        let scanErrors = activeToolReports.compactMap { t -> String? in
            guard let err = t.error, !err.isEmpty else { return nil }
            return "\(t.tool.name): \(err)"
        }
        let configErrors = report.pricing?.configErrors ?? []
        let syncErrors: [String] = {
            var list: [String] = []
            if let err = usageStore.catalogUpdateError, !err.isEmpty {
                list.append(err)
            } else if let err = report.pricing?.lastError, !err.isEmpty {
                list.append(L10n.text("Catalog sync failed: \(err)", zh: "价格目录同步失败：\(err)", lang: lang))
            }
            return list
        }()

        return VStack(alignment: .leading, spacing: 6) {
            if let coverage = historyCoverageLine(report: report) {
                HStack(spacing: 4) {
                    Text(coverage)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Image(systemName: "info.circle")
                        .font(.system(size: 9))
                        .foregroundStyle(.tertiary)
                }
                .help(
                    L10n.text(
                        "Vendor CLIs prune old logs, so earlier history can't be recovered. Everything indexed from here on is kept in local SQLite.",
                        zh: "官方 CLI 会定期清理旧日志，安装前已被清理的记录无法找回。此后索引的记录会由 AI Usage 保存在本地 SQLite 中。",
                        lang: lang
                    )
                )
            }

            if !notice.items.isEmpty {
                HStack(spacing: 6) {
                    HStack(spacing: 4) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 9))
                            .foregroundStyle(Color(nsColor: .systemOrange))
                        Text(notice.title)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(Color(nsColor: .systemOrange))
                    }
                    .help(notice.tooltip)
                    Spacer(minLength: 4)
                    if !notice.editableModels.isEmpty {
                        Button(action: onUpdateCatalog) {
                            HStack(spacing: 3) {
                                if usageStore.isUpdatingPrices {
                                    ProgressView()
                                        .controlSize(.mini)
                                }
                                Text(L10n.text("Update", zh: "更新", lang: lang))
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                        .disabled(usageStore.isUpdatingPrices)
                        .help(L10n.text("Update pricing catalog from LiteLLM / models.dev", zh: "从 LiteLLM / models.dev 更新模型价格目录", lang: lang))

                        Button(L10n.text("Edit prices.json", zh: "编辑 prices.json", lang: lang)) {
                            store.editPrices(for: notice.editableModels)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color(nsColor: .systemOrange).opacity(0.08))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color(nsColor: .systemOrange).opacity(0.28), lineWidth: 0.75)
                )
            }

            HStack(spacing: 6) {
                Text(formatCatalogStatus(report.pricing))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                Spacer(minLength: 4)
            }

            ForEach(
                syncErrors + configErrors + scanErrors + (store.currentError.map { [$0] } ?? []) + (store.actionError.map { [$0] } ?? []),
                id: \.self
            ) { err in
                Text(err)
                    .font(.caption2)
                    .foregroundStyle(Color(nsColor: .systemRed))
                    .lineLimit(2)
                    .help(err)
            }
        }
        .padding(.horizontal, 2)
    }

    private func emptyStateView(days: Int) -> some View {
        let lang = appLanguage.resolved
        let mascotTool = store.selectedTool ?? visibleTools.first ?? .codex
        return VStack(spacing: 6) {
            if showAvatars {
                ToolAvatar(tool: mascotTool, mood: .happy)
            } else {
                Image(systemName: "chart.bar.xaxis")
                    .font(.system(size: 24, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.bottom, 2)
            }
            Text(L10n.text("No local usage in the last \(days) days", zh: "最近 \(days) 天暂无本地用量记录", lang: lang))
                .font(.subheadline.weight(.semibold))
            Text(L10n.text("Session logs appear here once recorded.", zh: "本地产生会话日志后会显示在这里。", lang: lang))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 24)
        .frame(maxWidth: .infinity)
        .glassCard(
            tint: activeTint,
            cornerRadius: 14,
            strokeGradient: activeStrokeGradient,
            strokeOpacity: 0.09
        )
    }

    private func errorPlaceholder(_ message: String) -> some View {
        let lang = appLanguage.resolved
        let mascotTool = store.selectedTool ?? visibleTools.first ?? .codex
        return VStack(spacing: 8) {
            if showAvatars {
                ToolAvatar(tool: mascotTool, mood: .dizzy)
            } else {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(Color(nsColor: .systemOrange))
            }
            Text(message)
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 12)
            Button(L10n.text("Retry", zh: "重试", lang: lang)) { store.reloadCurrent() }
                .buttonStyle(.bordered)
                .controlSize(.small)
        }
        .padding(.vertical, 20)
        .frame(maxWidth: .infinity)
        .glassCard(
            tint: activeTint,
            cornerRadius: 14,
            strokeGradient: activeStrokeGradient,
            strokeOpacity: 0.09
        )
    }

    private var loadingPlaceholder: some View {
        let lang = appLanguage.resolved
        let mascotTool = store.selectedTool ?? visibleTools.first ?? .codex
        return VStack(spacing: 8) {
            if showAvatars {
                ToolAvatar(tool: mascotTool, mood: .busy)
            }
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.small)
                Text(
                    store.isCurrentSlowLoading
                        ? L10n.text("Scanning local logs…", zh: "正在扫描本地日志…", lang: lang)
                        : L10n.text("Loading analytics…", zh: "正在加载统计…", lang: lang)
                )
                    .font(.callout.weight(.medium))
            }
            if store.isCurrentSlowLoading && store.selectedTimeframe != .week {
                Text(L10n.text("First scan indexes older logs; later opens are instant.", zh: "首次扫描会索引历史日志，之后打开将瞬间加载。", lang: lang))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 32)
        .frame(maxWidth: .infinity)
        .glassCard(
            tint: activeTint,
            cornerRadius: 14,
            strokeGradient: activeStrokeGradient,
            strokeOpacity: 0.09
        )
    }
}

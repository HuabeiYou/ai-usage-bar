import AppKit
import SwiftUI

struct ActivePeriodicSchedule: TimelineSchedule {
    let interval: TimeInterval
    let isActive: Bool

    func entries(from startDate: Date, mode: Mode) -> AnySequence<Date> {
        if !isActive {
            return AnySequence([startDate])
        }
        return AnySequence(sequence(first: startDate) { $0.addingTimeInterval(interval) })
    }
}

struct GlassCardModifier: ViewModifier {
    let tintColors: [Color]
    let cornerRadius: CGFloat
    let strokeGradient: [Color]?
    let strokeOpacity: Double
    let isHighlighted: Bool

    private var washColors: [Color] {
        guard !tintColors.isEmpty else {
            return [Color.clear]
        }
        if tintColors.count == 1 {
            return [tintColors[0].opacity(0.09), tintColors[0].opacity(0.02)]
        }
        return tintColors.map { $0.opacity(0.05) }
    }

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .background {
                shape
                    .fill(isHighlighted ? AnyShapeStyle(.fill.tertiary) : AnyShapeStyle(.fill.quaternary))
                    .overlay(
                        shape.fill(
                            LinearGradient(
                                colors: washColors,
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                    )
            }
            .clipShape(shape)
            .overlay {
                if let strokeGradient, !strokeGradient.isEmpty {
                    shape.strokeBorder(
                        LinearGradient(
                            colors: strokeGradient,
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 0.75
                    )
                } else {
                    shape.strokeBorder(Color.primary.opacity(strokeOpacity), lineWidth: 0.75)
                }
            }
    }
}

extension View {
    func glassCard(
        tint: [Color] = [],
        cornerRadius: CGFloat = 14,
        strokeGradient: [Color]? = nil,
        strokeOpacity: Double = 0.09,
        isHighlighted: Bool = false
    ) -> some View {
        modifier(GlassCardModifier(
            tintColors: tint,
            cornerRadius: cornerRadius,
            strokeGradient: strokeGradient,
            strokeOpacity: strokeOpacity,
            isHighlighted: isHighlighted
        ))
    }
}

struct PointingHandModifier: ViewModifier {
    @State private var isHovering = false
    let onHoverChange: ((Bool) -> Void)?

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) {
            content
                .pointerStyle(.link)
                .onHover { hovering in
                    guard hovering != isHovering else { return }
                    isHovering = hovering
                    onHoverChange?(hovering)
                }
                .onDisappear {
                    if isHovering {
                        isHovering = false
                        onHoverChange?(false)
                    }
                }
        } else {
            content
                .onHover { hovering in
                    guard hovering != isHovering else { return }
                    isHovering = hovering
                    onHoverChange?(hovering)
                    if hovering {
                        NSCursor.pointingHand.push()
                    } else {
                        NSCursor.pop()
                    }
                }
                .onDisappear {
                    if isHovering {
                        isHovering = false
                        onHoverChange?(false)
                        NSCursor.pop()
                    }
                }
        }
    }
}

extension View {
    func pointingHandCursor(onHover: ((Bool) -> Void)? = nil) -> some View {
        modifier(PointingHandModifier(onHoverChange: onHover))
    }
}

enum GlassSegmentPalette {
    static let thumbFill = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(white: 1.0, alpha: 0.14)
            : NSColor(white: 1.0, alpha: 0.88)
    }

    static let thumbStroke = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(white: 1.0, alpha: 0.14)
            : NSColor(white: 0.0, alpha: 0.07)
    }
}

struct GlassSegmentedControl<Option: Hashable & Identifiable>: View {
    let options: [Option]
    @Binding var selection: Option
    let label: (Option) -> String
    var font: Font = .caption
    var verticalPadding: CGFloat = 5
    var horizontalPadding: CGFloat = 6
    var cornerRadius: CGFloat = 10

    @Namespace private var thumbNamespace
    @State private var hoveredOption: Option?

    var body: some View {
        let trackShape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let thumbRadius = max(4, cornerRadius - 3)
        let thumbShape = RoundedRectangle(cornerRadius: thumbRadius, style: .continuous)

        HStack(spacing: 2) {
            ForEach(options) { option in
                let isSelected = selection == option
                let isHovered = hoveredOption == option
                Button {
                    guard selection != option else { return }
                    withAnimation(.easeOut(duration: 0.18)) {
                        selection = option
                    }
                } label: {
                    Text(label(option))
                        .font(font.weight(isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? .primary : .secondary)
                        .opacity(isSelected ? 1.0 : (isHovered ? 0.95 : 0.85))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, verticalPadding)
                        .padding(.horizontal, horizontalPadding)
                        .background {
                            if isSelected {
                                thumbShape
                                    .fill(Color(nsColor: GlassSegmentPalette.thumbFill))
                                    .overlay(
                                        thumbShape.strokeBorder(Color(nsColor: GlassSegmentPalette.thumbStroke), lineWidth: 0.75)
                                    )
                                    .shadow(color: Color.black.opacity(0.08), radius: 2, y: 0.5)
                                    .matchedGeometryEffect(id: "thumb", in: thumbNamespace)
                            } else if isHovered {
                                thumbShape
                                    .fill(Color.primary.opacity(0.05))
                            }
                        }
                        .contentShape(thumbShape)
                }
                .buttonStyle(.plain)
                .pointingHandCursor { hovering in
                    if hovering {
                        hoveredOption = option
                    } else if hoveredOption == option {
                        hoveredOption = nil
                    }
                }
            }
        }
        .padding(3)
        .background(trackShape.fill(.fill.quaternary))
        .overlay(trackShape.strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75))
    }
}

struct PopoverRootView: View {
    @ObservedObject var store: UsageStore
    @ObservedObject var reportStore: ReportStore
    @ObservedObject var settingsStore: SettingsStore
    @ObservedObject var nav: PopoverNavigation
    let onOpenSettings: () -> Void

    @AppStorage(TrustCardState.defaultsKey) private var trustCardSeenVersion: Int = 0

    private var screenTransition: AnyTransition {
        if nav.isForward {
            .asymmetric(
                insertion: .move(edge: .trailing).combined(with: .opacity),
                removal: .move(edge: .leading).combined(with: .opacity)
            )
        } else {
            .asymmetric(
                insertion: .move(edge: .leading).combined(with: .opacity),
                removal: .move(edge: .trailing).combined(with: .opacity)
            )
        }
    }

    private var screenBinding: Binding<PopoverScreen> {
        Binding(
            get: { nav.screen },
            set: { next in
                if next == .analytics {
                    nav.goToAnalytics()
                } else {
                    nav.goToUsage()
                }
            }
        )
    }

    var body: some View {
        let lang = settingsStore.language
        TimelineView(ActivePeriodicSchedule(interval: 60, isActive: store.isPopoverOpen)) { context in
            VStack(alignment: .leading, spacing: 8) {
                topBar

                ZStack(alignment: .topLeading) {
                    if nav.showingTrustInfo {
                        TrustDetailView(
                            dbPath: settingsStore.dbPath,
                            onRevealDatabase: { settingsStore.revealDatabase() },
                            onClose: { nav.dismissTrustInfo() }
                        )
                        .padding(14)
                        .glassCard(cornerRadius: 14, strokeOpacity: 0.09)
                        .transition(.opacity)
                    } else if nav.screen == .usage {
                        UsagePane(
                            store: store,
                            now: context.date,
                            availableScreenHeight: nav.availableScreenHeight,
                            showAvatars: settingsStore.showAvatars,
                            showWelcomeCard: trustCardSeenVersion < TrustCardState.currentVersion,
                            onDismissWelcome: {
                                withAnimation(.easeOut(duration: 0.16)) {
                                    trustCardSeenVersion = TrustCardState.currentVersion
                                }
                            },
                            onShowTrustDetails: {
                                nav.toggleTrustInfo()
                            }
                        )
                        .transition(screenTransition)
                    } else {
                        AnalyticsPane(
                            store: reportStore,
                            usageStore: store,
                            availableScreenHeight: nav.availableScreenHeight,
                            showAvatars: settingsStore.showAvatars,
                            onUpdateCatalog: { store.syncCatalogOnly() }
                        )
                        .transition(screenTransition)
                    }
                }
                .clipped()

                sharedFooter(at: context.date)
                    .padding(.top, 2)
            }
            .padding(12)
            .frame(width: 440)
            .fixedSize(horizontal: false, vertical: true)
            .fontDesign(.rounded)
            .environment(\.appLanguage, lang)
            .environment(\.locale, lang.resolved.locale)
            .background {
                if nav.screen == .analytics {
                    Button("") { nav.goToUsage() }
                        .keyboardShortcut("[", modifiers: .command)
                        .labelsHidden()
                        .opacity(0)
                        .frame(width: 0, height: 0)
                        .accessibilityHidden(true)
                }
            }
        }
    }

    private var topBar: some View {
        GlassSegmentedControl(
            options: PopoverScreen.allCases,
            selection: screenBinding,
            label: \.label,
            font: .subheadline,
            verticalPadding: 5,
            cornerRadius: 11
        )
    }

    @ViewBuilder
    private func sharedFooter(at now: Date) -> some View {
        let isAnalytics = nav.screen == .analytics
        let footerText = isAnalytics
            ? reportStore.footer(at: now, fallback: store.footer(at: now))
            : store.footer(at: now)
        let hasError = isAnalytics
            ? (reportStore.currentError != nil && !reportStore.isCurrentLoading)
            : (store.refreshError != nil && !store.isRefreshing)
        let isBusy = isAnalytics ? reportStore.isCurrentLoading : store.isRefreshing

        HStack(alignment: .center, spacing: 2) {
            Text(footerText)
                .font(.caption)
                .foregroundStyle(hasError ? Color(nsColor: .systemRed) : .secondary)
                .lineLimit(1)
                .help(footerText)

            Spacer(minLength: 4)

            FooterIconButton(
                systemName: "arrow.clockwise",
                accessibilityLabel: L10n.text("Refresh", zh: "刷新"),
                helpText: L10n.text("Refresh (⌘R)", zh: "刷新 (⌘R)"),
                symbolSize: 11.5,
                yOffset: -1.0,
                isDisabled: isBusy
            ) {
                if isAnalytics {
                    reportStore.reloadCurrent()
                } else {
                    store.refresh()
                }
            }

            FooterIconButton(
                systemName: nav.showingTrustInfo ? "questionmark.circle.fill" : "questionmark.circle",
                accessibilityLabel: L10n.text("How it works & Privacy", zh: "原理与隐私"),
                helpText: L10n.text("How it works & Privacy", zh: "原理与隐私"),
                symbolSize: 11.5,
                yOffset: -0.5,
                isActive: nav.showingTrustInfo,
                isDisabled: false
            ) {
                nav.toggleTrustInfo()
            }

            FooterIconButton(
                systemName: "gearshape",
                accessibilityLabel: L10n.text("Settings", zh: "设置"),
                helpText: L10n.text("Settings (⌘,)", zh: "设置 (⌘,)"),
                symbolSize: 11.5,
                yOffset: -0.5,
                isDisabled: false,
                action: onOpenSettings
            )

            Rectangle()
                .fill(Color.primary.opacity(0.12))
                .frame(width: 0.75, height: 11)
                .padding(.horizontal, 3)

            FooterIconButton(
                systemName: "power",
                accessibilityLabel: L10n.text("Quit AI Usage", zh: "退出 AI Usage"),
                helpText: L10n.text("Quit AI Usage (⌘Q)", zh: "退出 AI Usage (⌘Q)"),
                symbolSize: 11.5,
                yOffset: -0.5,
                hoverColor: Color(nsColor: .systemRed),
                isDisabled: false
            ) {
                NSApp.terminate(nil)
            }
        }
        .padding(.leading, 4)
    }
}

struct FooterIconButton: View {
    let systemName: String
    let accessibilityLabel: String
    let helpText: String
    var symbolSize: CGFloat = 12
    var yOffset: CGFloat = 0
    var hoverColor: Color? = nil
    var isActive: Bool = false
    let isDisabled: Bool
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: symbolSize, weight: .medium))
                .offset(y: yOffset)
                .foregroundStyle(
                    isDisabled
                        ? AnyShapeStyle(.tertiary)
                        : ((isHovering || isActive) ? AnyShapeStyle(hoverColor ?? .primary) : AnyShapeStyle(.secondary))
                )
                .frame(width: 24, height: 24)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill((isHovering || isActive) && !isDisabled ? AnyShapeStyle(.fill.tertiary) : AnyShapeStyle(Color.clear))
                )
                .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .pointingHandCursor { isHovering = $0 }
        .help(helpText)
        .accessibilityLabel(accessibilityLabel)
    }
}

private struct UsageContentHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

struct UsagePane: View {
    @Environment(\.appLanguage) private var appLanguage
    @ObservedObject var store: UsageStore
    let now: Date
    let availableScreenHeight: CGFloat
    let showAvatars: Bool
    let showWelcomeCard: Bool
    let onDismissWelcome: () -> Void
    let onShowTrustDetails: () -> Void

    @State private var contentHeight: CGFloat = 0

    private var maxScrollHeight: CGFloat {
        max(180, min(600, availableScreenHeight - 180))
    }

    private var contentVStack: some View {
        VStack(alignment: .leading, spacing: 8) {
            if showWelcomeCard {
                TrustWelcomeCard(
                    onDismiss: onDismissWelcome,
                    onShowDetails: onShowTrustDetails
                )
                .transition(.opacity)
            }
            ForEach(store.report?.visibleTools ?? UsageTool.allCases, id: \.self) { tool in
                toolSection(tool, at: now)
            }
            if let report = store.report {
                PricingWarningBanner(
                    summary: report.apiCostSummary,
                    pricing: report.pricing,
                    isUpdatingPrices: store.isUpdatingPrices,
                    justUpdatedCatalog: store.justUpdatedCatalog,
                    priceActionError: store.priceActionError,
                    onUpdateCatalog: { store.refresh(updatePrices: true) },
                    onEditPrices: { store.editPrices(for: $0) }
                )
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            GeometryReader { geo in
                Color.clear.preference(key: UsageContentHeightKey.self, value: geo.size.height)
            }
        )
    }

    var body: some View {
        Group {
            if contentHeight > maxScrollHeight + 0.5 {
                ScrollView(.vertical, showsIndicators: true) {
                    contentVStack
                }
                .frame(height: maxScrollHeight)
            } else {
                contentVStack
            }
        }
        .onPreferenceChange(UsageContentHeightKey.self) { height in
            if height > 1, abs(height - contentHeight) > 0.5 {
                contentHeight = height
            }
        }
    }

    private func toolSection(_ tool: UsageTool, at now: Date) -> some View {
        let mood = store.report?[tool]?.mood ?? .happy
        return HStack(alignment: .center, spacing: 10) {
            if showAvatars {
                ToolAvatar(tool: tool, mood: mood)
            }
            VStack(alignment: .leading, spacing: 7) {
                HStack(alignment: .center, spacing: 6) {
                    if !showAvatars {
                        Circle()
                            .fill(tool.brandColor)
                            .frame(width: 7, height: 7)
                    }
                    Text(tool.name)
                        .font(.subheadline.bold())
                    if let staleSince = store.report?[tool]?.staleSince {
                        let ts = L10n.formatTimeHM(staleSince, lang: appLanguage.resolved)
                        Text(L10n.text("as of \(ts)", zh: "截至 \(ts)", lang: appLanguage.resolved))
                            .font(.caption2)
                            .foregroundStyle(Color(nsColor: .systemOrange))
                            .help(store.report?[tool]?.staleError ?? L10n.text("Refresh failed; showing last known limits.", zh: "刷新失败，正显示上次已知额度。", lang: appLanguage.resolved))
                    }
                    Spacer(minLength: 4)
                    Image(systemName: tool.charmSymbol)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(
                            LinearGradient(
                                colors: tool.barGradientColors,
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .opacity(0.75)
                        .accessibilityHidden(true)
                }
                if let report = store.report, let usage = report[tool] {
                    if let error = usage.error {
                        let displayError = L10n.toolError(error, lang: appLanguage.resolved)
                        Text(displayError)
                            .font(.caption)
                            .foregroundStyle(usage.isInactive ? AnyShapeStyle(.secondary) : AnyShapeStyle(Color(nsColor: .systemRed).secondary))
                            .lineLimit(1)
                            .help(displayError)
                    } else {
                        ForEach(usage.windows.indices, id: \.self) { index in
                            UsageRow(window: usage.windows[index], gradient: tool.barGradientColors, now: now)
                        }
                    }
                    if tool == .codex && !usage.resetCredits.isEmpty {
                        ResetCreditsSection(credits: usage.resetCredits, warnDays: report.resetWarnDays, now: now)
                    }
                } else if let err = store.refreshError, !store.isRefreshing {
                    Text(err)
                        .font(.caption)
                        .foregroundStyle(Color(nsColor: .systemRed).secondary)
                        .lineLimit(2)
                        .help(err)
                } else {
                    Text(L10n.text("Checking quota…", zh: "正在查询额度…", lang: appLanguage.resolved))
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 10)
        .padding(.horizontal, showAvatars ? 10 : 12)
        .glassCard(
            tint: [tool.brandColor],
            cornerRadius: 14,
            strokeGradient: [tool.brandColor.opacity(0.34), tool.brandColor.opacity(0.10)]
        )
    }
}

struct ToolAvatar: View {
    @Environment(\.appLanguage) private var appLanguage
    let tool: UsageTool
    let mood: ToolMood

    var body: some View {
        let _ = appLanguage
        ZStack {
            Circle()
                .fill(
                    RadialGradient(
                        colors: [tool.brandColor.opacity(0.28), tool.brandColor.opacity(0.0)],
                        center: .center,
                        startRadius: 6,
                        endRadius: 46
                    )
                )
                .frame(width: 86, height: 86)

            if let image = tool.chibiImage(mood: mood) {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 88, height: 88)
            }
        }
        .frame(width: 92, height: 96)
        .help("\(tool.name) · \(mood.label)")
    }
}

struct UsageRow: View {
    @Environment(\.appLanguage) private var appLanguage
    let window: UsageWindow
    let gradient: [Color]
    let now: Date

    var body: some View {
        let lang = appLanguage.resolved
        let pace = WeeklyPace(window: window, now: now)
        VStack(alignment: .leading, spacing: 4) {
            let warning = warningColor(forLeft: window.leftPct).map(Color.init(nsColor:))
            HStack {
                Text(L10n.windowLabel(window.label, lang: lang))
                Spacer()
                Text(L10n.text("\(window.leftPct)% left", zh: "剩余 \(window.leftPct)%", lang: lang))
                    .monospacedDigit()
                    .foregroundStyle(warning ?? .primary)
            }
            .font(.callout)

            let fraction = Double(min(window.leftPct, 100)) / 100
            let fillColors = warning.map { [$0.opacity(0.82), $0] } ?? gradient
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(.fill.tertiary)
                        .overlay(alignment: .leading) {
                            let fillWidth = geometry.size.width * fraction
                            Capsule()
                                .fill(LinearGradient(
                                    colors: fillColors,
                                    startPoint: .leading,
                                    endPoint: .trailing
                                ))
                                .overlay(alignment: .top) {
                                    Capsule()
                                        .fill(.white.opacity(0.24))
                                        .frame(height: 2)
                                        .padding(.horizontal, 2)
                                        .padding(.top, 0.5)
                                }
                                .frame(width: fillWidth)
                        }
                        .frame(height: 6)

                    if let pace {
                        let rawX = geometry.size.width * pace.timeLeftFraction
                        let markerX = min(max(rawX, 2), max(2, geometry.size.width - 2))
                        ZStack {
                            Capsule()
                                .fill(Color(nsColor: .windowBackgroundColor).opacity(0.85))
                                .frame(width: 3.5, height: 10)
                            Capsule()
                                .fill(Color.primary.opacity(0.85))
                                .frame(width: 1.5, height: 8)
                        }
                        .position(x: markerX, y: geometry.size.height / 2)
                    }
                }
            }
            .frame(height: pace != nil ? 10 : 6)
            .accessibilityHidden(true)

            if let reset = window.resetsAt {
                let dur = relativeDuration(until: reset, from: now, lang: lang)
                HStack(spacing: 6) {
                    Text(L10n.text("resets in \(dur)", zh: "\(dur)后重置", lang: lang))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    if let pace, let forecast = pace.forecastText {
                        Spacer(minLength: 4)
                        Text(forecast)
                            .monospacedDigit()
                            .foregroundStyle(pace.color)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                }
                .font(.caption)
            }
        }
        .resetTimeHelp(window.resetsAt, extraLine: pace?.tooltipLine)
    }
}

struct UnpricedNotice {
    let items: [(tool: UsageTool, item: UnpricedModel)]
    let lang: ResolvedLanguage

    static func displayName(_ model: String, lang: ResolvedLanguage) -> String {
        model == PricingCatalog.unknownAgyModel
            ? L10n.text("Unknown model", zh: "未记录模型", lang: lang)
            : model
    }

    private var hasUnknownModel: Bool {
        items.contains { $0.item.model == PricingCatalog.unknownAgyModel }
    }

    var editableModels: [String] {
        var seen = Set<String>()
        return items.compactMap { entry in
            let model = entry.item.model
            return model != PricingCatalog.unknownAgyModel && seen.insert(model).inserted ? model : nil
        }
    }

    var title: String {
        let count = editableModels.count
        if hasUnknownModel {
            if count > 0 { return L10n.text("Unpriced usage", zh: "部分用量未定价", lang: lang) }
            let tokens = formatCompactCount(items.reduce(0) { $0 + $1.item.tokens })
            return L10n.text(
                "Antigravity · \(tokens) tokens unpriced",
                zh: "Antigravity · \(tokens) 个 token 未定价",
                lang: lang
            )
        }
        let noun = count == 1 ? "model" : "models"
        return L10n.text("\(count) \(noun) unpriced", zh: "\(count) 个模型未定价", lang: lang)
    }

    var tooltip: String {
        var lines = [L10n.text("These tokens count toward usage but have no API value estimate.", zh: "以下 token 已计入用量，未计入等效 API 价值。", lang: lang)]
        for (tool, item) in items {
            let name = Self.displayName(item.model, lang: lang)
            lines.append(L10n.text(
                "\(name) (\(tool.name)) · \(item.tokens.formatted()) tokens",
                zh: "\(name)（\(tool.name)）· \(item.tokens.formatted()) 个 token",
                lang: lang
            ))
        }
        if hasUnknownModel {
            lines.append(L10n.text(
                "Antigravity omitted the model name for some steps, so their price is unknown.",
                zh: "Antigravity 未记录部分步骤的模型名称，无法确定价格。",
                lang: lang
            ))
        }
        if !editableModels.isEmpty {
            lines.append(L10n.text(
                "For named models, update the catalog or set a price in prices.json.",
                zh: "对已记录名称的模型，可更新价格目录或在 prices.json 中设置价格。",
                lang: lang
            ))
        }
        return lines.joined(separator: "\n")
    }
}

struct PricingWarningBanner: View {
    @Environment(\.appLanguage) private var appLanguage
    let summary: ApiCostSummary?
    let pricing: PricingInfo?
    let isUpdatingPrices: Bool
    let justUpdatedCatalog: Bool
    let priceActionError: String?
    let onUpdateCatalog: () -> Void
    let onEditPrices: ([String]) -> Void

    private var unpricedList: [(tool: UsageTool, item: UnpricedModel)] { summary?.unpriced ?? [] }
    private var hasUnpriced: Bool { !unpricedList.isEmpty }
    private var hasSyncError: Bool { !(pricing?.lastError?.isEmpty ?? true) }
    private var catalogIsVeryStale: Bool { (pricing?.ageHours ?? 0) > 168 }
    private var showSyncErrorInUsage: Bool {
        hasSyncError && (catalogIsVeryStale || unpricedList.contains { $0.item.model != PricingCatalog.unknownAgyModel })
    }
    private var configErrors: [String] { pricing?.configErrors ?? [] }
    private var shouldShow: Bool { hasUnpriced || showSyncErrorInUsage || !configErrors.isEmpty || priceActionError != nil }

    private var firstErrorLine: String? {
        let lang = appLanguage.resolved
        if showSyncErrorInUsage, let err = pricing?.lastError, !err.isEmpty {
            return L10n.text("Catalog sync failed: \(err)", zh: "价格目录同步失败：\(err)", lang: lang)
        }
        if let err = configErrors.first { return err }
        if let err = priceActionError, !err.isEmpty { return err }
        return nil
    }

    var body: some View {
        let lang = appLanguage.resolved
        if shouldShow {
            let notice = UnpricedNotice(items: unpricedList, lang: lang)
            let editableModels = notice.editableModels
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    if hasUnpriced {
                        HStack(spacing: 4) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 9))
                                .foregroundStyle(Color(nsColor: .systemOrange))
                            Text(notice.title)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                        }
                        .help(notice.tooltip)
                    } else if hasSyncError {
                        Text(L10n.text("Catalog sync failed", zh: "价格目录同步失败", lang: lang))
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(Color(nsColor: .systemRed))
                    } else {
                        Text(L10n.text("Pricing config issue", zh: "价格配置有误", lang: lang))
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(Color(nsColor: .systemRed))
                    }

                    Spacer(minLength: 4)

                    if !editableModels.isEmpty || showSyncErrorInUsage {
                        Button(action: onUpdateCatalog) {
                            HStack(spacing: 3) {
                                if isUpdatingPrices {
                                    ProgressView()
                                        .controlSize(.mini)
                                }
                                Text(L10n.text("Update", zh: "更新", lang: lang))
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                        .disabled(isUpdatingPrices)
                        .help(L10n.text("Update pricing catalog from LiteLLM / models.dev", zh: "从 LiteLLM / models.dev 更新模型价格目录", lang: lang))
                    }

                    if justUpdatedCatalog && !editableModels.isEmpty {
                        Button(L10n.text("Edit prices.json", zh: "编辑 prices.json", lang: lang)) {
                            onEditPrices(editableModels)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.mini)
                    } else if !editableModels.isEmpty || !configErrors.isEmpty || priceActionError != nil || !hasUnpriced {
                        Button(L10n.text("Edit prices.json", zh: "编辑 prices.json", lang: lang)) {
                            onEditPrices(editableModels)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }
                }

                if let err = firstErrorLine {
                    Text(err)
                        .font(.caption2)
                        .foregroundStyle(Color(nsColor: .systemRed))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .help(err)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color(nsColor: .systemOrange).opacity(0.08))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color(nsColor: .systemOrange).opacity(0.32), lineWidth: 0.75)
            )
        }
    }
}

struct ResetCreditsSection: View {
    @Environment(\.appLanguage) private var appLanguage
    let credits: [ResetCredit]
    let warnDays: Int
    let now: Date

    var body: some View {
        let lang = appLanguage.resolved
        VStack(alignment: .leading, spacing: 4) {
            Text(L10n.text("Free resets · \(credits.count) unused", zh: "免费重置 · 剩余 \(credits.count) 次", lang: lang))
                .font(.caption.weight(.semibold))
            ForEach(credits.indices, id: \.self) { index in
                let credit = credits[index]
                let warning = credit.isExpiring(within: warnDays, at: now)
                HStack(spacing: 5) {
                    if warning {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .accessibilityLabel(L10n.text("Expiring soon", zh: "即将过期", lang: lang))
                    }
                    Text(L10n.creditTitle(credit.title, lang: lang))
                    Spacer()
                    if let expiry = credit.expiresAt {
                        let dur = relativeDuration(until: expiry, from: now, lang: lang)
                        Text(L10n.text("expires in \(dur)", zh: "\(dur)后过期", lang: lang))
                            .foregroundStyle(warning ? Color(nsColor: .systemOrange) : .secondary)
                    } else {
                        Text("-").foregroundStyle(.secondary)
                    }
                }
                .font(.caption)
                .foregroundStyle(warning ? Color(nsColor: .systemOrange) : .primary)
                .resetTimeHelp(credit.expiresAt)
            }
        }
    }
}

extension View {
    @ViewBuilder
    func resetTimeHelp(_ date: Date?, extraLine: String? = nil) -> some View {
        if let date {
            let timestamp = L10n.formatFullTimestamp(date)
            if let extraLine {
                help("\(timestamp)\n\(extraLine)")
            } else {
                help(timestamp)
            }
        } else {
            self
        }
    }
}

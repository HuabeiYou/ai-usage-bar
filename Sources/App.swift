import AppKit
import Combine
import SwiftUI

@MainActor
final class PopoverHostingController: NSHostingController<PopoverRootView> {
    var onCancelOperation: (() -> Bool)?

    override func cancelOperation(_ sender: Any?) {
        if onCancelOperation?() == true {
            return
        }
        super.cancelOperation(sender)
    }
}

@MainActor
final class StatusItemController: NSObject, NSPopoverDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let popover = NSPopover()
    private let store: UsageStore
    private let reportStore: ReportStore
    private let settingsStore: SettingsStore
    private let onOpenSettings: (NSScreen?) -> Void
    private let nav = PopoverNavigation()
    private var cancellables = Set<AnyCancellable>()
    private var keyMonitor: Any?
    private var menuBeginObserver: (any NSObjectProtocol)?
    private var menuEndObserver: (any NSObjectProtocol)?
    private var windowKeyObserver: (any NSObjectProtocol)?
    private var screenChangeObserver: (any NSObjectProtocol)?
    private var isMenuTracking = false

    init(
        store: UsageStore,
        reportStore: ReportStore,
        settingsStore: SettingsStore,
        onOpenSettings: @escaping (NSScreen?) -> Void
    ) {
        self.store = store
        self.reportStore = reportStore
        self.settingsStore = settingsStore
        self.onOpenSettings = onOpenSettings
        super.init()

        nav.onEnterAnalytics = { [weak reportStore] in
            reportStore?.analyticsWillAppear()
        }
        nav.onLeaveAnalytics = { [weak reportStore] in
            reportStore?.analyticsWillDisappear()
        }

        popover.behavior = .transient
        popover.delegate = self

        let rootView = PopoverRootView(
            store: store,
            reportStore: reportStore,
            settingsStore: settingsStore,
            nav: nav,
            onOpenSettings: { [weak self] in self?.openSettings() }
        )
        let content = PopoverHostingController(rootView: rootView)
        content.onCancelOperation = { [weak self] in
            guard let self else { return false }
            if self.nav.showingTrustInfo {
                self.nav.dismissTrustInfo()
                return true
            }
            guard self.nav.screen == .analytics else { return false }
            self.nav.goToUsage()
            return true
        }
        content.sizingOptions = .preferredContentSize
        popover.contentViewController = content

        item.button?.target = self
        item.button?.action = #selector(togglePopover)

        store.$report
            .combineLatest(settingsStore.$menuBarMode, settingsStore.$language)
            .sink { [weak self] report, mode, _ in
                self?.renderTitle(report, mode: mode)
            }
            .store(in: &cancellables)

        menuBeginObserver = NotificationCenter.default.addObserver(
            forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.isMenuTracking = true }
        }
        menuEndObserver = NotificationCenter.default.addObserver(
            forName: NSMenu.didEndTrackingNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.isMenuTracking = false }
        }
        windowKeyObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self,
                      self.popover.contentViewController?.view.window?.isKeyWindow == true else { return }
                self.updateScreenHeight()
                self.store.checkPricesFileChanged()
                self.reportStore.checkPricesFileChanged(isAnalyticsVisible: self.nav.screen == .analytics)
            }
        }
        screenChangeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeScreenNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.updateScreenHeight()
            }
        }
    }

    func stop() {
        removeKeyMonitor()
        if let menuBeginObserver {
            NotificationCenter.default.removeObserver(menuBeginObserver)
            self.menuBeginObserver = nil
        }
        if let menuEndObserver {
            NotificationCenter.default.removeObserver(menuEndObserver)
            self.menuEndObserver = nil
        }
        if let windowKeyObserver {
            NotificationCenter.default.removeObserver(windowKeyObserver)
            self.windowKeyObserver = nil
        }
        if let screenChangeObserver {
            NotificationCenter.default.removeObserver(screenChangeObserver)
            self.screenChangeObserver = nil
        }
    }

    private func updateScreenHeight() {
        let height = popover.contentViewController?.view.window?.screen?.visibleFrame.height
            ?? item.button?.window?.screen?.visibleFrame.height
            ?? NSScreen.main?.visibleFrame.height
            ?? 900
        if abs(nav.availableScreenHeight - height) > 1 {
            nav.availableScreenHeight = height
        }
    }

    func invalidateAnalyticsIfNeeded(repriced: AnalyticsReport? = nil) {
        reportStore.invalidateAndReloadIfNeeded(isAnalyticsVisible: nav.screen == .analytics, repriced: repriced)
    }

    func showPopover() {
        guard let button = item.button else { return }
        if popover.isDetached, let win = popover.contentViewController?.view.window {
            NSApp.activate()
            win.makeKeyAndOrderFront(nil)
        } else if !popover.isShown {
            NSApp.activate()
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
    }

    func popoverShouldDetach(_ popover: NSPopover) -> Bool {
        true
    }

    func popoverDidDetach(_ popover: NSPopover) {
        nav.isDetached = true
        if let win = popover.contentViewController?.view.window {
            win.title = "AI Usage"
        }
        updateScreenHeight()
    }

    func popoverWillShow(_ notification: Notification) {
        store.isPopoverOpen = true
        updateScreenHeight()
        store.checkPricesFileChanged()
        reportStore.checkPricesFileChanged(isAnalyticsVisible: nav.screen == .analytics)
        installKeyMonitor()
    }

    func popoverWillClose(_ notification: Notification) {
        store.isPopoverOpen = false
    }

    func popoverDidClose(_ notification: Notification) {
        store.isPopoverOpen = false
        removeKeyMonitor()
        nav.reset()
        reportStore.analyticsDidClose()
    }

    private func openSettings() {
        let targetScreen = popover.contentViewController?.view.window?.screen
            ?? item.button?.window?.screen
        if !popover.isDetached && popover.isShown {
            popover.performClose(nil)
        }
        onOpenSettings(targetScreen)
    }

    private func closePopoverOrWindow() {
        if popover.isDetached, let win = popover.contentViewController?.view.window {
            win.performClose(nil)
        } else {
            popover.performClose(nil)
        }
    }

    private func installKeyMonitor() {
        removeKeyMonitor()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let consumed = MainActor.assumeIsolated {
                self?.handleKeyDown(event) ?? false
            }
            return consumed ? nil : event
        }
    }

    private func removeKeyMonitor() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
    }

    private func handleKeyDown(_ event: NSEvent) -> Bool {
        guard !isMenuTracking,
              let popoverWindow = popover.contentViewController?.view.window,
              event.window === popoverWindow,
              popoverWindow.isKeyWindow,
              popoverWindow.attachedSheet == nil else {
            return false
        }

        let relevant: NSEvent.ModifierFlags = [.command, .option, .control, .shift]
        let mods = event.modifierFlags.intersection(relevant)

        if event.keyCode == 53 && mods.isEmpty {
            if nav.showingTrustInfo {
                nav.dismissTrustInfo()
                return true
            }
            if nav.screen == .analytics {
                nav.goToUsage()
                return true
            }
            return false
        }

        guard mods == .command,
              let key = event.charactersIgnoringModifiers?.lowercased() else {
            return false
        }

        switch key {
        case "w":
            closePopoverOrWindow()
            return true
        case ",":
            openSettings()
            return true
        case "q":
            NSApp.terminate(nil)
            return true
        case "r":
            if nav.screen == .analytics {
                reportStore.reloadCurrent()
            } else {
                store.refresh()
            }
            return true
        case "1", "2", "3":
            return nav.screen == .analytics && reportStore.handleKey(key)
        default:
            return false
        }
    }

    private func renderTitle(_ report: UsageReport?, mode: MenuBarDisplayMode) {
        guard let button = item.button else { return }
        let size = NSFont.systemFontSize
        let font = NSFont.systemFont(ofSize: size)
        let tagFont = NSFont.systemFont(ofSize: max(10, size - 2), weight: .semibold)
        let digits = NSFont.monospacedDigitSystemFont(ofSize: size, weight: .regular)

        guard let report else {
            if mode == .iconOnly {
                button.attributedTitle = NSAttributedString(string: "")
                button.image = compactIconImage(lowestLeft: nil, isStale: false, hasExpiringCredit: false)
            } else {
                button.image = nil
                button.attributedTitle = NSAttributedString(string: "AI…", attributes: [.font: font])
            }
            button.toolTip = "AI Usage"
            button.setAccessibilityLabel(L10n.text("AI Usage loading", zh: "AI Usage 正在加载"))
            return
        }

        let now = Date()
        let reportIsStale = now.timeIntervalSince(report.generatedAt) >= 1200
        let visible = report.visibleTools

        // Build full tooltip & accessibility summary regardless of display mode.
        var tipParts: [String] = []
        var anyExpiringCredit = false
        var minLeft: Int? = nil
        var minTool: UsageTool? = nil
        var anyStale = reportIsStale

        for tool in visible {
            let usage = report[tool]
            if usage?.staleSince != nil { anyStale = true }
            if let left = usage?.lowestLeft(at: now) {
                if minLeft == nil || left < minLeft! {
                    minLeft = left
                    minTool = tool
                }
                if let staleSince = usage?.staleSince {
                    let ts = L10n.formatTimeHM(staleSince)
                    tipParts.append(L10n.text("\(tool.name) \(left)% (as of \(ts))", zh: "\(tool.name) \(left)%（截至 \(ts)）"))
                } else {
                    tipParts.append("\(tool.name) \(left)%")
                }
            } else {
                tipParts.append("\(tool.name) –")
            }
            if tool == .codex, let usage,
               usage.resetCredits.contains(where: { $0.isExpiring(within: report.resetWarnDays, at: now) }) {
                anyExpiringCredit = true
            }
        }
        if reportIsStale {
            let ts = L10n.formatTimeHM(report.generatedAt)
            tipParts.append(L10n.text("stale · as of \(ts)", zh: "已过期 · 截至 \(ts)"))
        }
        if let unpricedCount = report.apiCostSummary?.missingPrices.count, unpricedCount > 0 {
            tipParts.append(L10n.text("⚠ \(unpricedCount) unpriced", zh: "⚠ \(unpricedCount) 个未定价"))
        }
        let readable = tipParts.joined(separator: " · ")
        button.toolTip = readable
        button.setAccessibilityLabel(readable)

        switch mode {
        case .iconOnly:
            button.attributedTitle = NSAttributedString(string: "")
            button.image = compactIconImage(
                lowestLeft: minLeft,
                isStale: anyStale,
                hasExpiringCredit: anyExpiringCredit
            )
            return

        case .lowest:
            button.image = nil
            let title = NSMutableAttributedString()
            if let chosen = minTool ?? visible.first {
                let usage = report[chosen]
                let toolIsStale = (usage?.staleSince != nil) || reportIsStale
                let tagColor = toolIsStale ? chosen.brandNSColor.withAlphaComponent(0.6) : chosen.brandNSColor
                title.append(NSAttributedString(
                    string: chosen.abbreviation + "\u{200A}",
                    attributes: [.font: tagFont, .foregroundColor: tagColor]
                ))
                if let left = usage?.lowestLeft(at: now) {
                    var attributes: [NSAttributedString.Key: Any] = [.font: digits]
                    if let color = warningColor(forLeft: left) {
                        attributes[.foregroundColor] = toolIsStale ? color.withAlphaComponent(0.6) : color
                    } else if toolIsStale {
                        attributes[.foregroundColor] = NSColor.labelColor.withAlphaComponent(0.55)
                    }
                    title.append(NSAttributedString(string: "\(left)%", attributes: attributes))
                } else {
                    title.append(NSAttributedString(string: "–", attributes: [.font: font]))
                }
                if anyExpiringCredit, let warning = resetWarningSymbol(at: size) {
                    title.append(warning)
                }
            }
            button.attributedTitle = title
            return

        case .all:
            button.image = nil
            let title = NSMutableAttributedString()
            for (index, tool) in visible.enumerated() {
                if index > 0 {
                    title.append(NSAttributedString(string: " ", attributes: [.font: font]))
                }
                let usage = report[tool]
                let toolIsStale = (usage?.staleSince != nil) || reportIsStale
                let tagColor = toolIsStale ? tool.brandNSColor.withAlphaComponent(0.6) : tool.brandNSColor
                title.append(NSAttributedString(
                    string: tool.abbreviation + "\u{200A}",
                    attributes: [.font: tagFont, .foregroundColor: tagColor]
                ))
                if let left = usage?.lowestLeft(at: now) {
                    var attributes: [NSAttributedString.Key: Any] = [.font: digits]
                    if let color = warningColor(forLeft: left) {
                        attributes[.foregroundColor] = toolIsStale ? color.withAlphaComponent(0.6) : color
                    } else if toolIsStale {
                        attributes[.foregroundColor] = NSColor.labelColor.withAlphaComponent(0.55)
                    }
                    title.append(NSAttributedString(string: "\(left)", attributes: attributes))
                } else {
                    title.append(NSAttributedString(string: "–", attributes: [.font: font]))
                }
                if tool == .codex, anyExpiringCredit, let warning = resetWarningSymbol(at: size) {
                    title.append(warning)
                }
            }
            button.attributedTitle = title
        }
    }

    private func compactIconImage(lowestLeft: Int?, isStale: Bool, hasExpiringCredit: Bool) -> NSImage? {
        let symbolName: String
        if let left = lowestLeft {
            switch left {
            case ...10: symbolName = "gauge.with.dots.needle.0percent"
            case ...40: symbolName = "gauge.with.dots.needle.33percent"
            case ...75: symbolName = "gauge.with.dots.needle.67percent"
            default: symbolName = "gauge.with.dots.needle.100percent"
            }
        } else {
            symbolName = "gauge.with.dots.needle.50percent"
        }

        let tintColor: NSColor? = {
            if let left = lowestLeft, let warn = warningColor(forLeft: left) {
                return isStale ? warn.withAlphaComponent(0.6) : warn
            }
            if hasExpiringCredit {
                return isStale ? NSColor.systemOrange.withAlphaComponent(0.6) : .systemOrange
            }
            return nil
        }()

        var config = NSImage.SymbolConfiguration(pointSize: 13.5, weight: .medium)
        if let tintColor {
            config = config.applying(.init(paletteColors: [tintColor]))
        }
        guard let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: "AI Usage")?
            .withSymbolConfiguration(config) else {
            return nil
        }
        image.isTemplate = (tintColor == nil)
        return image
    }

    private func resetWarningSymbol(at size: CGFloat) -> NSAttributedString? {
        let configuration = NSImage.SymbolConfiguration(pointSize: size, weight: .regular)
            .applying(.init(paletteColors: [.systemOrange]))
        guard let image = NSImage(systemSymbolName: "clock.badge.exclamationmark",
                                  accessibilityDescription: L10n.text("Codex free reset expiring", zh: "Codex 免费重置即将过期"))?
            .withSymbolConfiguration(configuration) else { return nil }
        image.isTemplate = false
        let attachment = NSTextAttachment()
        attachment.image = image
        return NSAttributedString(attachment: attachment)
    }

    @objc private func togglePopover() {
        guard let button = item.button else { return }
        if popover.isDetached, let win = popover.contentViewController?.view.window {
            if win.isKeyWindow {
                win.performClose(nil)
            } else {
                NSApp.activate()
                win.makeKeyAndOrderFront(nil)
            }
        } else if popover.isShown {
            popover.performClose(nil)
        } else {
            NSApp.activate()
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let store = UsageStore()
    private let reportStore = ReportStore()
    private let settingsStore = SettingsStore()
    private let notificationManager = NotificationManager()
    private var statusItem: StatusItemController?
    private var settingsWindow: SettingsWindowController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let settingsController = SettingsWindowController(
            settingsStore: settingsStore,
            usageStore: store,
            notificationManager: notificationManager
        )
        settingsWindow = settingsController

        let controller = StatusItemController(
            store: store,
            reportStore: reportStore,
            settingsStore: settingsStore,
            onOpenSettings: { [weak settingsController] screen in
                settingsController?.show(on: screen)
            }
        )
        statusItem = controller

        reportStore.isUsageRefreshing = { [weak store] in
            store?.isRefreshing ?? false
        }
        store.onCatalogUpdated = { [weak controller] repriced in
            controller?.invalidateAnalyticsIfNeeded(repriced: repriced)
        }
        store.onWeeklyScan = { [weak reportStore] scan in
            reportStore?.prefetchWeek(scan)
        }
        store.onReportUpdated = { [weak self] previous, current in
            guard let self else { return }
            self.notificationManager.evaluateAndNotify(
                previous: previous,
                current: current,
                settings: self.settingsStore.notifications
            )
        }
        reportStore.onPricesMutated = { [weak store] in
            store?.refresh()
        }
        settingsStore.onSettingsSaved = { [weak controller] in
            controller?.invalidateAnalyticsIfNeeded()
        }
        settingsStore.onNotificationsEnabled = { [weak notificationManager] in
            notificationManager?.requestAuthorizationIfNeeded()
        }
        notificationManager.onNotificationClicked = { [weak controller] in
            controller?.showPopover()
        }

        // Check fresh install vs existing upgrade BEFORE the first log scan creates `usage.sqlite`.
        TrustCardState.initializeIfNeeded()

        // Load saved display mode, notification preferences, and history retention immediately on launch.
        settingsStore.load(force: true)
        store.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        statusItem?.stop()
        store.stop()
    }
}

@main
@MainActor
struct AIUsageBar {
    static func main() {
        signal(SIGPIPE, SIG_IGN)
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}

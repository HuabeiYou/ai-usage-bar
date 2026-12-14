import AppKit
import Combine
import ServiceManagement
import SwiftUI

struct LaunchAtLoginRow: View {
    @Environment(\.appLanguage) private var appLanguage
    @State private var status = SMAppService.mainApp.status
    @State private var error: String?
    private let service = SMAppService.mainApp

    private var isRegistered: Bool {
        status == .enabled || status == .requiresApproval
    }

    var body: some View {
        let lang = appLanguage.resolved
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text(L10n.text("Launch at login", zh: "登录时启动", lang: lang))
                        .font(.callout.weight(.medium))
                    Text(L10n.text("Keep tracking usage automatically in the menu bar.", zh: "自动在菜单栏持续跟踪额度与用量。", lang: lang))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Toggle(L10n.text("Launch at login", zh: "登录时启动", lang: lang), isOn: Binding(get: { isRegistered }, set: setLogin))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
            }
            if let error {
                Text(error)
                    .font(.caption2)
                    .foregroundStyle(Color(nsColor: .systemRed))
            } else if status == .requiresApproval {
                Text(L10n.text("Approval required in System Settings → Login Items.", zh: "需在「系统设置 → 登录项」中允许。", lang: lang))
                    .font(.caption2)
                    .foregroundStyle(Color(nsColor: .systemOrange))
            }
        }
        .onAppear { status = service.status }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            status = service.status
        }
    }

    private func setLogin(_ enabled: Bool) {
        do {
            if enabled {
                try service.register()
            } else {
                try service.unregister()
            }
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
        status = service.status
    }
}

final class SettingsWindow: NSWindow {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let relevant: NSEvent.ModifierFlags = [.command, .option, .control, .shift]
        let mods = event.modifierFlags.intersection(relevant)
        guard let key = event.charactersIgnoringModifiers?.lowercased() else {
            return super.performKeyEquivalent(with: event)
        }
        if mods == .command {
            switch key {
            case "w":
                performClose(nil)
                return true
            case "q":
                NSApp.terminate(nil)
                return true
            case "a":
                return NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: self)
            case "c":
                return NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: self)
            case "v":
                return NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: self)
            case "x":
                return NSApp.sendAction(#selector(NSText.cut(_:)), to: nil, from: self)
            case "z":
                return NSApp.sendAction(Selector(("undo:")), to: nil, from: self)
            default:
                break
            }
        } else if mods == [.command, .shift], key == "z" {
            return NSApp.sendAction(Selector(("redo:")), to: nil, from: self)
        }
        return super.performKeyEquivalent(with: event)
    }
}

@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    private var window: SettingsWindow?
    private let settingsStore: SettingsStore
    private let usageStore: UsageStore
    private let notificationManager: NotificationManager
    private var cancellables = Set<AnyCancellable>()

    init(
        settingsStore: SettingsStore,
        usageStore: UsageStore,
        notificationManager: NotificationManager
    ) {
        self.settingsStore = settingsStore
        self.usageStore = usageStore
        self.notificationManager = notificationManager
        super.init()

        settingsStore.$language
            .sink { [weak self] lang in
                self?.window?.title = L10n.text("AI Usage Settings", zh: "AI Usage 设置", lang: lang.resolved)
            }
            .store(in: &cancellables)
    }

    func show(on preferredScreen: NSScreen? = nil) {
        let win = window ?? makeWindow()
        window = win
        settingsStore.load(force: true)
        notificationManager.refreshAuthorizationStatus()
        if !win.isVisible {
            position(win, on: preferredScreen)
        }
        NSApp.activate()
        win.makeKeyAndOrderFront(nil)
        win.orderFrontRegardless()
    }

    private func position(_ win: NSWindow, on preferredScreen: NSScreen?) {
        win.layoutIfNeeded()
        let mouse = NSEvent.mouseLocation
        let screen = preferredScreen
            ?? NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) })
            ?? NSScreen.main
        guard let visible = screen?.visibleFrame else {
            win.center()
            return
        }
        let size = win.frame.size
        // Optical center on the active display: centered horizontally, slightly above vertical middle.
        let rawX = visible.midX - size.width / 2
        let rawY = visible.minY + (visible.height - size.height) * 0.62
        let minX = visible.minX + 12
        let maxX = max(minX, visible.maxX - size.width - 12)
        let minY = visible.minY + 12
        let maxY = max(minY, visible.maxY - size.height - 12)
        let origin = NSPoint(
            x: min(max(rawX, minX), maxX).rounded(),
            y: min(max(rawY, minY), maxY).rounded()
        )
        win.setFrameOrigin(origin)
    }

    private func makeWindow() -> SettingsWindow {
        let rootView = SettingsView(
            settings: settingsStore,
            usageStore: usageStore,
            notificationManager: notificationManager,
            onDone: { [weak self] in self?.window?.performClose(nil) }
        )
        let host = NSHostingController(rootView: rootView)
        host.sizingOptions = .preferredContentSize
        let win = SettingsWindow(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 520),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        win.contentViewController = host
        win.title = L10n.text("AI Usage Settings", zh: "AI Usage 设置", lang: settingsStore.language.resolved)
        win.titlebarAppearsTransparent = true
        win.backgroundColor = .windowBackgroundColor
        win.isReleasedWhenClosed = false
        win.isRestorable = false
        win.tabbingMode = .disallowed
        win.collectionBehavior = [.moveToActiveSpace, .fullScreenNone]
        win.delegate = self
        return win
    }

    func windowDidBecomeKey(_ notification: Notification) {
        settingsStore.load(force: false)
        notificationManager.refreshAuthorizationStatus()
    }
}

struct SettingsView: View {
    @ObservedObject var settings: SettingsStore
    @ObservedObject var usageStore: UsageStore
    @ObservedObject var notificationManager: NotificationManager
    let onDone: () -> Void

    @State private var pendingShortenRetention: RetentionOption?
    @State private var showingTrustPopover = false

    private var controlsDisabled: Bool {
        settings.isLoading && !settings.hasLoadedOnce
    }

    private var formattedDbSize: String {
        guard settings.dbSizeBytes > 0 else {
            return L10n.text("Not created yet", zh: "尚未创建", lang: settings.language.resolved)
        }
        return ByteCountFormatter.string(fromByteCount: settings.dbSizeBytes, countStyle: .file)
    }

    var body: some View {
        let lang = settings.language
        VStack(alignment: .leading, spacing: 11) {
            generalSection
            notificationsSection
            historySection
            pricingSection
            footerBar
        }
        .padding(16)
        .frame(width: 420)
        .fixedSize(horizontal: false, vertical: true)
        .fontDesign(.rounded)
        .environment(\.appLanguage, lang)
        .environment(\.locale, lang.resolved.locale)
    }

    private func sectionHeader(_ title: String, subtitle: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            if let subtitle {
                Text(subtitle)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 2)
    }

    private var generalSection: some View {
        let lang = settings.language.resolved
        let langBinding = Binding<AppLanguage>(
            get: { settings.language },
            set: { settings.setLanguage($0) }
        )
        let modeBinding = Binding<MenuBarDisplayMode>(
            get: { settings.menuBarMode },
            set: { settings.setMenuBarMode($0) }
        )
        let avatarsBinding = Binding<Bool>(
            get: { settings.showAvatars },
            set: { settings.setShowAvatars($0) }
        )

        return VStack(alignment: .leading, spacing: 6) {
            sectionHeader(L10n.text("General", zh: "通用", lang: lang))
            VStack(alignment: .leading, spacing: 10) {
                LaunchAtLoginRow()

                Divider().opacity(0.5)

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(L10n.text("Language", zh: "界面语言", lang: lang))
                            .font(.callout.weight(.medium))
                        Spacer(minLength: 8)
                    }
                    GlassSegmentedControl(
                        options: AppLanguage.allCases,
                        selection: langBinding,
                        label: { $0.pickerLabel(in: lang) },
                        font: .caption,
                        verticalPadding: 4,
                        cornerRadius: 9
                    )
                }
                .disabled(controlsDisabled)
                .opacity(controlsDisabled ? 0.6 : 1.0)

                Divider().opacity(0.5)

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(L10n.text("Menu bar display", zh: "菜单栏显示", lang: lang))
                            .font(.callout.weight(.medium))
                        Spacer(minLength: 8)
                    }
                    GlassSegmentedControl(
                        options: MenuBarDisplayMode.allCases,
                        selection: modeBinding,
                        label: \.shortLabel,
                        font: .caption,
                        verticalPadding: 4,
                        cornerRadius: 9
                    )
                    Text(settings.menuBarMode.description)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .disabled(controlsDisabled)
                .opacity(controlsDisabled ? 0.6 : 1.0)

                Divider().opacity(0.5)

                HStack {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(L10n.text("Character avatars", zh: "角色立绘", lang: lang))
                            .font(.callout.weight(.medium))
                        Text(L10n.text("Show anime mascots in the popover.", zh: "在弹窗中显示随额度变化的角色立绘。", lang: lang))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    Toggle(L10n.text("Character avatars", zh: "角色立绘", lang: lang), isOn: avatarsBinding)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                }
                .disabled(controlsDisabled)
                .opacity(controlsDisabled ? 0.6 : 1.0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .glassCard(cornerRadius: 12, strokeOpacity: 0.09)
        }
    }

    private var notificationsSection: some View {
        let enabledBinding = Binding<Bool>(
            get: { settings.notifications.enabled },
            set: { next in
                var copy = settings.notifications
                copy.enabled = next
                settings.setNotifications(copy)
            }
        )
        let lowBinding = Binding<Bool>(
            get: { settings.notifications.onLowQuota },
            set: { next in
                var copy = settings.notifications
                copy.onLowQuota = next
                settings.setNotifications(copy)
            }
        )
        let resetBinding = Binding<Bool>(
            get: { settings.notifications.onReset },
            set: { next in
                var copy = settings.notifications
                copy.onReset = next
                settings.setNotifications(copy)
            }
        )
        let creditBinding = Binding<Bool>(
            get: { settings.notifications.onExpiringCredit },
            set: { next in
                var copy = settings.notifications
                copy.onExpiringCredit = next
                settings.setNotifications(copy)
            }
        )

        let lang = settings.language.resolved
        return VStack(alignment: .leading, spacing: 6) {
            sectionHeader(L10n.text("Notifications", zh: "通知", lang: lang))
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(L10n.text("Quota alerts", zh: "额度提醒", lang: lang))
                            .font(.callout.weight(.medium))
                        Text(L10n.text("Notify at most once per reset cycle.", zh: "每个重置周期最多提醒一次。", lang: lang))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    Toggle(L10n.text("Quota alerts", zh: "额度提醒", lang: lang), isOn: enabledBinding)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                }

                if settings.notifications.enabled {
                    Divider().opacity(0.5)

                    VStack(alignment: .leading, spacing: 6) {
                        notificationSubToggle(L10n.text("Low quota (≤10% or depleted)", zh: "低额度提醒（≤10% 或已耗尽）", lang: lang), isOn: lowBinding)
                        notificationSubToggle(L10n.text("Reset after running out (0%)", zh: "耗尽后重置恢复（0% 恢复时）", lang: lang), isOn: resetBinding)
                        notificationSubToggle(L10n.text("Expiring Codex free-reset credits", zh: "Codex 免费重置额度即将过期", lang: lang), isOn: creditBinding)
                    }

                    if notificationManager.authState == .denied {
                        HStack(spacing: 6) {
                            Image(systemName: "bell.slash.fill")
                                .font(.system(size: 10))
                                .foregroundStyle(Color(nsColor: .systemOrange))
                            Text(L10n.text("Disabled in macOS System Settings.", zh: "已在 macOS 系统设置中关闭通知。", lang: lang))
                                .font(.caption2)
                                .foregroundStyle(Color(nsColor: .systemOrange))
                            Spacer(minLength: 4)
                            Button(L10n.text("Open Settings", zh: "打开设置", lang: lang)) {
                                notificationManager.openSystemNotificationSettings()
                            }
                            .buttonStyle(.plain)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.primary)
                            .pointingHandCursor()
                        }
                        .padding(.top, 2)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .glassCard(cornerRadius: 12, strokeOpacity: 0.09)
            .disabled(controlsDisabled)
            .opacity(controlsDisabled ? 0.6 : 1.0)
            .animation(.easeOut(duration: 0.16), value: settings.notifications.enabled)
        }
    }

    private func notificationSubToggle(_ title: String, isOn: Binding<Bool>) -> some View {
        HStack {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Toggle(title, isOn: isOn)
                .labelsHidden()
                .toggleStyle(.checkbox)
                .controlSize(.small)
        }
    }

    private var historySection: some View {
        let retentionBinding = Binding<RetentionOption>(
            get: { settings.retentionSelection },
            set: { next in
                if settings.isShorteningRetention(to: next) {
                    pendingShortenRetention = next
                } else {
                    settings.setRetention(next)
                }
            }
        )

        let lang = settings.language.resolved
        return VStack(alignment: .leading, spacing: 6) {
            sectionHeader(L10n.text("History & Storage", zh: "历史与存储", lang: lang))

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(L10n.text("Keep local history", zh: "本地历史保留", lang: lang))
                            .font(.callout.weight(.medium))
                        Text(L10n.text("Older records stay even after vendor CLIs prune logs.", zh: "即使官方 CLI 清理旧日志，历史统计仍会保留。", lang: lang))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    Picker(L10n.text("Keep local history", zh: "本地历史保留", lang: lang), selection: retentionBinding) {
                        ForEach(settings.retentionOptions) { opt in
                            Text(opt.label).tag(opt)
                        }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(width: 112)
                    .disabled(controlsDisabled)
                }

                Divider().opacity(0.5)

                HStack(spacing: 6) {
                    Text(L10n.text("SQLite database · \(formattedDbSize)", zh: "SQLite 数据库 · \(formattedDbSize)", lang: lang))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .help(
                            "\(TrustCardState.displayPath(settings.dbPath))\n"
                            + L10n.text(
                                "Unencrypted local SQLite. Query or reuse it with any SQLite tool.",
                                zh: "未加密明文存储，随时可用任意 SQLite 工具查询或复用。",
                                lang: lang
                            )
                        )
                    Spacer()
                    Button(L10n.text("Reveal in Finder", zh: "在访达中显示", lang: lang)) {
                        settings.revealDatabase()
                    }
                    .buttonStyle(.plain)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
                    .pointingHandCursor()
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .glassCard(cornerRadius: 12, strokeOpacity: 0.09)
            .confirmationDialog(
                L10n.text("Shorten local history retention?", zh: "确认缩短本地历史保留期限？", lang: lang),
                isPresented: Binding(
                    get: { pendingShortenRetention != nil },
                    set: { if !$0 { pendingShortenRetention = nil } }
                ),
                titleVisibility: .visible
            ) {
                if let target = pendingShortenRetention {
                    Button(L10n.text("Keep \(target.label)", zh: "改为保留 \(target.label)", lang: lang), role: .destructive) {
                        pendingShortenRetention = nil
                        settings.setRetention(target)
                    }
                }
                Button(L10n.text("Cancel", zh: "取消", lang: lang), role: .cancel) {
                    pendingShortenRetention = nil
                }
            } message: {
                if let target = pendingShortenRetention {
                    Text(L10n.text(
                        "Records older than \(target.label) whose original vendor logs were pruned will be permanently deleted on the next scan.",
                        zh: "下次扫描时，超过 \(target.label) 且原始 CLI 日志已被清理的历史记录将被永久删除。",
                        lang: lang
                    ))
                }
            }
        }
    }

    private var pricingSection: some View {
        let lang = settings.language.resolved
        let pricing = usageStore.report?.pricing
        let errorLine: String? = {
            if let err = usageStore.catalogUpdateError, !err.isEmpty { return err }
            if let err = pricing?.lastError, !err.isEmpty {
                return L10n.text("Catalog sync failed: \(err)", zh: "价格目录同步失败：\(err)", lang: lang)
            }
            if let err = settings.configErrors.first { return err }
            return nil
        }()

        return VStack(alignment: .leading, spacing: 6) {
            sectionHeader(
                L10n.text("Pricing Catalog", zh: "价格目录", lang: lang),
                subtitle: L10n.text(
                    "From LiteLLM & models.dev · brand-new models may show as unpriced.",
                    zh: "来自公开的 LiteLLM 与 models.dev；刚发布的新模型可能暂显示未定价。",
                    lang: lang
                )
            )

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text(formatCatalogStatus(pricing))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                    Spacer(minLength: 4)

                    Button {
                        usageStore.syncCatalogOnly()
                    } label: {
                        HStack(spacing: 4) {
                            if usageStore.isUpdatingPrices {
                                ProgressView()
                                    .controlSize(.mini)
                            }
                            Text(L10n.text("Update", zh: "更新", lang: lang))
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(usageStore.isUpdatingPrices)

                    Button(L10n.text("Edit prices.json…", zh: "编辑 prices.json…", lang: lang)) {
                        settings.openPricesFile()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                if let errorLine {
                    Text(errorLine)
                        .font(.caption2)
                        .foregroundStyle(Color(nsColor: .systemRed))
                        .lineLimit(2)
                        .help(errorLine)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .glassCard(cornerRadius: 12, strokeOpacity: 0.09)
        }
    }

    private var footerBar: some View {
        let lang = settings.language.resolved
        return HStack(spacing: 8) {
            Button {
                showingTrustPopover.toggle()
            } label: {
                Label(L10n.text("How it works & Privacy", zh: "原理与隐私", lang: lang), systemImage: "questionmark.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .pointingHandCursor()
            .popover(isPresented: $showingTrustPopover, arrowEdge: .top) {
                TrustDetailView(
                    dbPath: settings.dbPath,
                    onRevealDatabase: {
                        showingTrustPopover = false
                        settings.revealDatabase()
                    }
                )
                .padding(14)
                .frame(width: 350)
                .environment(\.appLanguage, settings.language)
                .environment(\.locale, settings.language.resolved.locale)
            }

            Spacer(minLength: 4)

            if settings.isSaving {
                ProgressView()
                    .controlSize(.mini)
                Text(L10n.text("Saving…", zh: "正在保存…", lang: lang))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if let err = settings.saveError {
                Text(err)
                    .font(.caption2)
                    .foregroundStyle(Color(nsColor: .systemRed))
                    .lineLimit(1)
                    .help(err)
            } else if settings.savedFlash {
                Label(L10n.text("Saved", zh: "已保存", lang: lang), systemImage: "checkmark.circle.fill")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(Color(nsColor: .systemGreen))
                    .transition(.opacity)
            }

            Button(L10n.text("Done", zh: "完成", lang: lang)) {
                onDone()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .animation(.easeOut(duration: 0.16), value: settings.savedFlash)
    }
}

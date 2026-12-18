import Foundation
import SwiftUI
import os

enum ResolvedLanguage: Sendable, Equatable {
    case en
    case zh

    var isChinese: Bool { self == .zh }

    var locale: Locale {
        switch self {
        case .en: Locale(identifier: "en_US")
        case .zh: Locale(identifier: "zh_Hans_CN")
        }
    }
}

enum AppLanguage: String, CaseIterable, Identifiable, Codable, Sendable, Hashable {
    case system
    case en
    case zh

    var id: String { rawValue }

    var resolved: ResolvedLanguage {
        switch self {
        case .en:
            return .en
        case .zh:
            return .zh
        case .system:
            let preferred = Locale.preferredLanguages.first?.lowercased() ?? ""
            return preferred.hasPrefix("zh") ? .zh : .en
        }
    }

    func pickerLabel(in lang: ResolvedLanguage) -> String {
        switch self {
        case .system: lang.isChinese ? "跟随系统" : "System"
        case .en: "English"
        case .zh: "简体中文"
        }
    }
}

private struct AppLanguageEnvironmentKey: EnvironmentKey {
    static let defaultValue: AppLanguage = .system
}

extension EnvironmentValues {
    var appLanguage: AppLanguage {
        get { self[AppLanguageEnvironmentKey.self] }
        set { self[AppLanguageEnvironmentKey.self] = newValue }
    }
}

enum L10n {
    private static let storage = OSAllocatedUnfairLock<AppLanguage>(initialState: .system)

    static var current: AppLanguage {
        storage.withLock { $0 }
    }

    static var resolved: ResolvedLanguage {
        current.resolved
    }

    static var isZh: Bool {
        resolved.isChinese
    }

    static var locale: Locale {
        resolved.locale
    }

    static func setLanguage(_ language: AppLanguage) {
        storage.withLock { $0 = language }
    }

    static func text(_ en: String, zh: String, lang: ResolvedLanguage? = nil) -> String {
        (lang ?? resolved).isChinese ? zh : en
    }

    static func apiValueHelp(_ summary: String, unnamedTokens: Int, lang: ResolvedLanguage) -> String {
        guard unnamedTokens > 0 else { return summary }
        let count = unnamedTokens.formatted(.number.locale(lang.locale))
        let note = text(
            "Antigravity logged \(count) tokens without a model name. They count toward Tokens but are excluded from API value.",
            zh: "Antigravity 有 \(count) 个 token 未记录模型名，已计入用量，未计入 API 价值。",
            lang: lang
        )
        return summary + "\n" + note
    }

    /// Display-only localization for raw canonical window labels emitted by CLI fetchers.
    /// Keeps `UsageWindow.label` canonical for weekly detection and notification dedup keys.
    static func windowLabel(_ raw: String, lang: ResolvedLanguage? = nil) -> String {
        let target = lang ?? resolved
        guard target.isChinese else { return raw }

        switch raw.lowercased() {
        case "weekly":
            return "每周"
        case "5h":
            return "5小时"
        case "session (5h)":
            return "会话 (5小时)"
        case "weekly (all models)":
            return "每周 (全部模型)"
        case "limit":
            return "额度"
        default:
            break
        }

        if raw.hasPrefix("weekly (") && raw.hasSuffix(")") {
            let inner = String(raw.dropFirst("weekly (".count).dropLast())
            if inner.lowercased() == "all models" {
                return "每周 (全部模型)"
            }
            return "每周 (\(inner))"
        }
        if raw.hasPrefix("session (") && raw.hasSuffix(")") {
            let inner = String(raw.dropFirst("session (".count).dropLast())
            let localizedInner = inner.lowercased() == "5h" ? "5小时" : inner
            return "会话 (\(localizedInner))"
        }
        if raw.hasSuffix(" weekly") {
            let prefix = String(raw.dropLast(" weekly".count))
            return "\(prefix) 每周"
        }
        if raw.hasSuffix(" 5h") {
            let prefix = String(raw.dropLast(" 5h".count))
            return "\(prefix) 5小时"
        }
        return raw
    }

    static func creditTitle(_ raw: String, lang: ResolvedLanguage? = nil) -> String {
        let target = lang ?? resolved
        guard target.isChinese else { return raw }
        switch raw.lowercased() {
        case "full reset":
            return "完整重置"
        case "reset credit":
            return "重置额度"
        default:
            return raw
        }
    }

    static func toolError(_ raw: String, lang: ResolvedLanguage? = nil) -> String {
        let target = lang ?? resolved
        guard target.isChinese else { return raw }
        let lower = raw.lowercased()
        if lower == "no usage windows" {
            return "暂无额度窗口数据"
        }
        if lower.hasSuffix(" not found") {
            let prefix = String(raw.dropLast(" not found".count))
            return "未找到 \(prefix)"
        }
        if lower == "not logged in" || lower == "not signed in" {
            return "尚未登录"
        }
        return raw
    }

    static func formatTimeHM(_ date: Date, lang: ResolvedLanguage? = nil) -> String {
        let loc = (lang ?? resolved).locale
        return date.formatted(Date.FormatStyle(locale: loc).hour().minute())
    }

    static func formatMonthDay(_ date: Date, lang: ResolvedLanguage? = nil) -> String {
        let loc = (lang ?? resolved).locale
        return date.formatted(Date.FormatStyle(locale: loc).month(.abbreviated).day())
    }

    static func formatWeekday(_ date: Date, lang: ResolvedLanguage? = nil) -> String {
        let loc = (lang ?? resolved).locale
        return date.formatted(Date.FormatStyle(locale: loc).weekday(.abbreviated))
    }

    static func formatWeekdayMonthDay(_ date: Date, lang: ResolvedLanguage? = nil) -> String {
        let loc = (lang ?? resolved).locale
        return date.formatted(Date.FormatStyle(locale: loc).weekday(.abbreviated).month(.abbreviated).day())
    }

    static func formatFullTimestamp(_ date: Date, lang: ResolvedLanguage? = nil) -> String {
        let loc = (lang ?? resolved).locale
        return date.formatted(Date.FormatStyle(locale: loc).year().month(.abbreviated).day().hour().minute().second().timeZone())
    }
}

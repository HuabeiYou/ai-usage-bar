import AppKit
import SwiftUI

enum TrustPoint: CaseIterable, Identifiable {
    case localPrivacy
    case officialCLIs
    case publicPricing
    case openHistory

    var id: Self { self }

    var symbol: String {
        switch self {
        case .localPrivacy: "lock.shield"
        case .officialCLIs: "terminal"
        case .publicPricing: "tag"
        case .openHistory: "cylinder.split.1x2"
        }
    }

    func shortTitle(in lang: ResolvedLanguage) -> String {
        switch self {
        case .localPrivacy:
            L10n.text("100% local", zh: "完全本地", lang: lang)
        case .officialCLIs:
            L10n.text("Official CLIs", zh: "仅用官方 CLI", lang: lang)
        case .publicPricing:
            L10n.text("Public pricing", zh: "公开价格表", lang: lang)
        case .openHistory:
            L10n.text("Your history", zh: "历史归你所有", lang: lang)
        }
    }

    func gist(in lang: ResolvedLanguage) -> String {
        switch self {
        case .localPrivacy:
            L10n.text("Logs never leave this Mac.", zh: "日志与统计从不离开本机。", lang: lang)
        case .officialCLIs:
            L10n.text("TOS-safe; zero token scraping or ban risk.", zh: "完全合规，绝不读凭证，零封号风险。", lang: lang)
        case .publicPricing:
            L10n.text("API value via LiteLLM & models.dev.", zh: "API 价值来自 LiteLLM 与 models.dev。", lang: lang)
        case .openHistory:
            L10n.text("Unencrypted local SQLite, kept forever.", zh: "明文 SQLite 本地存储，默认永久保留。", lang: lang)
        }
    }

    func detailTitle(in lang: ResolvedLanguage) -> String {
        switch self {
        case .localPrivacy:
            L10n.text("100% local & private", zh: "完全本地，隐私优先", lang: lang)
        case .officialCLIs:
            L10n.text("TOS-compliant official CLIs only", zh: "仅调官方 CLI，完全合规零封号风险", lang: lang)
        case .publicPricing:
            L10n.text("Transparent API pricing", zh: "公开透明的价格计算", lang: lang)
        case .openHistory:
            L10n.text("Your history, open SQLite", zh: "本地永久保留，明文可复用", lang: lang)
        }
    }

    func detailBody(in lang: ResolvedLanguage) -> String {
        switch self {
        case .localPrivacy:
            L10n.text(
                "Session logs and usage stats stay on this Mac. The only network request AI Usage itself makes is downloading public price lists from LiteLLM and models.dev — nothing about you is ever uploaded.",
                zh: "你的会话日志与用量统计始终留在本地。AI Usage 自身唯一联网操作只是拉取 LiteLLM 与 models.dev 的公开模型价格表，绝不上传任何个人数据。",
                lang: lang
            )
        case .officialCLIs:
            L10n.text(
                "Unlike tools that extract OAuth tokens, browser cookies, or Keychain credentials to call private APIs, AI Usage never touches credentials. It only runs the official codex, claude, and agy CLIs and reads local logs they already write — zero ban risk.",
                zh: "不同于部分提取 OAuth 令牌、Cookie 或钥匙串凭证去调非公开接口的工具，AI Usage 绝不触碰任何凭证，只调用官方自带的 codex、claude、agy 命令并读取它们本就写在本地的日志，完全合规、零封号风险。",
                lang: lang
            )
        case .publicPricing:
            L10n.text(
                "\"API value\" estimates what your tokens would cost at public API rates from LiteLLM and models.dev. Brand-new models may show as unpriced until upstream updates — click Update, or add a custom price in prices.json.",
                zh: "「API 价值」按 LiteLLM 与 models.dev 的公开 API 单价估算。刚发布的新模型在上游价格表更新前可能暂显示「未定价」或略有偏差，可点击「更新」或在 prices.json 中自定义。",
                lang: lang
            )
        case .openHistory:
            L10n.text(
                "Vendor CLIs periodically prune old logs, so history deleted before install can't be recovered. Everything AI Usage indexes is stored in an unencrypted local SQLite database — kept forever by default (adjustable in Settings) and freely reusable with any SQLite tool.",
                zh: "官方 CLI 会定期清理早期缓存，安装前已清理的历史无法找回。AI Usage 索引后的记录会单独保存在未加密的本地 SQLite 文件中，默认永久保留（可在设置中调整天数），随时可用任意 SQLite 工具查询或复用。",
                lang: lang
            )
        }
    }
}

enum TrustCardState {
    static let defaultsKey = "trustCardSeenVersion"
    static let currentVersion = 1

    /// Call once on app init, before the first log scan creates `usage.sqlite`, so existing
    /// upgrading users aren't interrupted while brand-new installs see the welcome card once.
    static func initializeIfNeeded(config: BackendConfig = .standard, defaults: UserDefaults = .standard) {
        guard defaults.object(forKey: defaultsKey) == nil else { return }
        let fm = FileManager.default
        if fm.fileExists(atPath: config.scanDBPath) || fm.fileExists(atPath: config.legacyScanDBPath) {
            defaults.set(currentVersion, forKey: defaultsKey)
        }
    }

    static func displayPath(_ rawPath: String) -> String {
        let home = NSHomeDirectory()
        if rawPath.hasPrefix(home) {
            return "~" + rawPath.dropFirst(home.count)
        }
        return rawPath
    }
}

struct TrustWelcomeCard: View {
    @Environment(\.appLanguage) private var appLanguage
    let onDismiss: () -> Void
    let onShowDetails: () -> Void

    var body: some View {
        let lang = appLanguage.resolved
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "checkmark.shield.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color(nsColor: .systemGreen))
                Text(L10n.text("Private by design", zh: "本地运行，隐私优先", lang: lang))
                    .font(.subheadline.bold())
                Spacer(minLength: 4)
                Button(L10n.text("Got it", zh: "知道了", lang: lang)) {
                    onDismiss()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .pointingHandCursor()
            }

            VStack(alignment: .leading, spacing: 4) {
                ForEach(TrustPoint.allCases) { point in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Image(systemName: point.symbol)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(width: 15, alignment: .center)
                        Text("\(Text(point.shortTitle(in: lang)).fontWeight(.semibold))  \(Text(point.gist(in: lang)).foregroundStyle(.secondary))")
                            .font(.caption)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    .help(point.detailBody(in: lang))
                }
            }

            HStack(spacing: 4) {
                Text(L10n.text("Revisit anytime with ? below.", zh: "可随时点击下方 ? 再次查看。", lang: lang))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                Spacer(minLength: 4)
                Button(L10n.text("Details", zh: "详细说明", lang: lang)) {
                    onShowDetails()
                }
                .buttonStyle(.plain)
                .font(.caption2.weight(.medium))
                .foregroundStyle(.secondary)
                .pointingHandCursor()
            }
            .padding(.top, 1)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .glassCard(cornerRadius: 14, strokeOpacity: 0.09)
    }
}

struct TrustDetailView: View {
    @Environment(\.appLanguage) private var appLanguage
    let dbPath: String
    let onRevealDatabase: () -> Void
    var onClose: (() -> Void)? = nil

    var body: some View {
        let lang = appLanguage.resolved
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 7) {
                Image(systemName: "checkmark.shield.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color(nsColor: .systemGreen))
                Text(L10n.text("How it works & Privacy", zh: "原理与隐私", lang: lang))
                    .font(.headline)
                Spacer(minLength: 4)
                if let onClose {
                    Button(L10n.text("Done", zh: "返回", lang: lang)) {
                        onClose()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .pointingHandCursor()
                }
            }

            VStack(alignment: .leading, spacing: 11) {
                ForEach(TrustPoint.allCases) { point in
                    HStack(alignment: .top, spacing: 9) {
                        Image(systemName: point.symbol)
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(width: 18, alignment: .center)
                            .padding(.top, 1.5)
                        VStack(alignment: .leading, spacing: 2.5) {
                            Text(point.detailTitle(in: lang))
                                .font(.callout.weight(.semibold))
                            Text(point.detailBody(in: lang))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }

            Divider().opacity(0.5)

            HStack(spacing: 8) {
                Text(TrustCardState.displayPath(dbPath))
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                Spacer(minLength: 4)
                Button(L10n.text("Reveal in Finder", zh: "在访达中显示", lang: lang)) {
                    onRevealDatabase()
                }
                .buttonStyle(.plain)
                .font(.caption2.weight(.medium))
                .foregroundStyle(.secondary)
                .pointingHandCursor()
            }
        }
        .fontDesign(.rounded)
    }
}

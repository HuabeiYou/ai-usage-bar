# AI Usage

[English](README.md) | **简体中文**

在 macOS 菜单栏查看 **Codex**、**Claude Code** 和 **Antigravity** 的剩余额度，了解本周额度还能用多久。打开统计页，可以按天、按模型比较 Token 用量、缓存命中率和等效 API 价值。

采用 **100% 纯 Swift 6** 构建（支持 macOS 14+，无 Xcode 工程、无 SwiftPM 第三方依赖、无 Python 依赖，常驻内存约 28 MB）。

<p align="center">
  <img src="screenshots/hero.zh-CN.png" alt="AI Usage 的剩余额度面板、近 7 天 Token 用量柱状图和各模型明细" width="880" />
</p>

> [!IMPORTANT]
> **会话日志留在你的 Mac 上。** AI Usage 通过官方的 `codex`、`claude` 和 `agy` 命令查询额度，在本机计算用量，并将索引保存在未加密的 SQLite 文件中。[了解数据来源](#隐私与数据来源)

## 功能亮点

- **实时额度与消耗节奏**：展示会话（5 小时）与每周剩余额度、重置倒计时、每周进度标尺与耗尽预测，以及 Codex 即将过期的免费重置次数。未安装或未登录的工具会自动隐藏。
- **紧凑菜单栏模式**：在设置中自由切换 **全部工具**（`X 82  C 61  A 38`）、**最低额度**（`A 38%`）或 **仅图标**（低额度时自动变橙/红），非常适合刘海屏 MacBook。
- **随额度变化的 Q 版立绘（可选）**：内置 12 张原创 MIT 许可 Q 版角色立绘（`Happy` / `Busy` / `Dizzy` / `Depleted` 四档状态），一眼看懂各家额度状态；也可在设置中关闭 **角色立绘**，切换为极简紧凑布局。
- **中英双语界面**：默认自动跟随 macOS 系统语言，支持在设置中实时切换 **跟随系统 / English / 简体中文**（无需重启）。
- **低额度与恢复通知**：可选原生 macOS 通知（默认关闭，每个重置周期最多提醒一次），支持低额度（≤10% 或已耗尽）、耗尽后重置恢复（从 0% 恢复时）以及 Codex 免费重置即将过期提醒。
- **内置统计分析（7天 / 30天 / 90天）**：按天统计等效 API 价值、Token 数、缓存命中率与模型明细，通过本地 SQLite（`~/.local/share/ai-usage/usage.sqlite`）增量索引保存，即使官方 CLI 清理旧日志，已索引的历史记录仍会保留。
- **自动价格目录同步**：通过 ETag 缓存自动同步 LiteLLM 与 `models.dev` 模型价格，并支持在 `~/.config/ai-usage/prices.json` 中自定义价格、别名或忽略特定模型。
- **完整快捷键支持**：`⌘R` 刷新、`⌘,` 打开设置、`⌘1`/`⌘2`/`⌘3` 切换统计周期、`Esc` / `⌘[` 返回额度页、`⌘W` 关闭、`⌘Q` 退出；拖动弹窗即可分离为悬浮窗口。

<details>
<summary>预览全部 12 张随额度变化的 Q 版角色立绘</summary>
<p align="center">
  <img src="screenshots/avatars.png" alt="12 张 MIT 许可 Q 版角色立绘状态一览" width="760" />
</p>
</details>

## 安装方式

需要 **macOS 14 (Sonoma) 或更高版本**（支持 Apple Silicon 与 Intel 通用架构）。

### 方式一：从源码一键编译（推荐，无 Gatekeeper 拦截）

需要先安装 Xcode Command Line Tools（`xcode-select --install`）：

```sh
git clone https://github.com/HuabeiYou/ai-usage-bar.git
cd ai-usage-bar
./build.sh
open "$HOME/Applications/AI Usage.app"
```

### 方式二：下载预编译 Universal Binary 压缩包

1. 下载 [AI-Usage-v1.1-macos-universal.zip](https://github.com/HuabeiYou/ai-usage-bar/releases/download/v1.1/AI-Usage-v1.1-macos-universal.zip)，核对 [SHA-256 校验值](https://github.com/HuabeiYou/ai-usage-bar/releases/download/v1.1/AI-Usage-v1.1-macos-universal.zip.sha256)。
2. 解压并将 **AI Usage.app** 拖入 `/Applications`。
3. 由于本免费开源版本使用 ad-hoc 本地签名（未购买 $99/年 Apple Developer ID 公证），首次打开前需移除 macOS 的下载隔离属性：

```sh
xattr -cr "/Applications/AI Usage.app"
open "/Applications/AI Usage.app"
```

### 方式三：Homebrew

```sh
brew install --cask huabeiyou/tap/ai-usage
xattr -cr "/Applications/AI Usage.app"
```

`xattr` 一步的原因同方式二。

## 隐私与数据来源

登录由各家的官方 CLI 处理。AI Usage 通过以下命令查询额度，无需提取 OAuth Token、浏览器 Cookie 或钥匙串凭证。

- `codex app-server`（`account/rateLimits/read`）
- `claude auth status` 与 `claude -p /usage`
- `agy usage --json`（回退 `agy -p /usage --output-format json`）

应用启动时仅运行一次登录 Shell（`$SHELL -lic`）获取 `PATH`、`CODEX_HOME` 与 `CLAUDE_CONFIG_DIR`（不导入任何 API Key），以便自动发现通过 Homebrew、nvm、volta、fnm、bun 或 mise 安装的命令行工具。

统计报表完全基于你本机的会话日志（`~/.codex/sessions`、`~/.claude/projects`、`~/.gemini/antigravity*/brain`）离线计算。AI Usage 自身唯一的联网操作只是拉取 LiteLLM 与 `models.dev` 的公开模型价格目录，**绝不上传任何个人数据**。安装可选的 `zstd`（`brew install zstd`）后还可读取 Codex 归档的 `.jsonl.zst` 日志。

## 常见问题（FAQ）

- **打开统计页时，看到的是多久前的数据？**
  7 天报表和首页共用一次本地日志扫描，扫描完成就能显示，无需等待额度查询。打开统计页时，如果报表已生成 5 分钟或更久，应用会在后台刷新。要立即重扫当前时间段，在统计页按 **⌘R**。
- **Token 数是怎么算的？**
  总量为输入加输出。缓存读写计入输入，输出中已包含的推理 token 只算一次。将鼠标悬停在总量上可查看输入和输出明细，切换到「Token 数」可按用量查看模型排名。未定价的用量也计入总量，包括 Antigravity 未记录模型名的步骤，这部分不计入等效 API 价值。
- **怎样查看未计价的部分？**
  将鼠标悬停在「API 价值」上，可以看到 Antigravity 有多少 token 因缺少模型名而未计价。模型明细中这部分的价值显示为「—」。如果日志里有模型名但价格目录里没有对应的价格，应用仍会提醒。
- **升级后历史统计为什么会变化？**
  应用会重新检查所选时间段内仍保留的 Codex 和 Antigravity 日志。即使累计计数没有变化，Codex 上下文压缩产生的用量也会计入，响应和对应的计数记录只算一次。原日志已清理的历史记录仍会保留，但无法从中补回当时漏记的用量。
- **等效 API 价格是怎么计算的？为什么偶发出现「未定价」或价格偏差？**  
  价格数据来自公开的 LiteLLM 与 `models.dev` 目录。当厂商刚发布新模型时，上游价格表可能尚未及时收录——点击 **更新** 即可拉取最新目录，或直接在 `~/.config/ai-usage/prices.json` 中自行补充价格/别名。
- **为什么初次安装时看不到更早期的历史记录？**  
  各家官方 CLI 会定期清理较早的本地缓存，安装前已被清理的日志无法找回。只要安装后由 AI Usage 索引过的记录，就会单独保存在本地并**默认永久保留**（不再随 CLI 清理而丢失，也可在设置中改为按天数保留）。
- **本地数据库可以自己读取或二次利用吗？**  
  完全可以。`~/.local/share/ai-usage/usage.sqlite` 是**未加密的本地明文 SQLite 数据库**，你可以随时用任何 SQLite 工具自由查询、分析或导出。

## 配置与数据位置

所有设置均可在应用内 **设置** 弹窗（`⌘,`）中管理，并保存在本地：

- `~/.config/ai-usage/settings.json` — 界面语言、菜单栏显示模式、角色立绘开关、通知偏好与本地历史保留期限（默认永久保留）。
- `~/.config/ai-usage/prices.json` — 可选的自定义模型价格、模型别名与忽略列表。
- `~/.local/share/ai-usage/usage.sqlite` — 本地增量日志索引数据库。

在 macOS 上运行 `./Tests/run.sh`，可用临时样例验证日志解析、Token 统计和增量索引。

## 构建通用架构发布包

如需自行构建 `arm64` + `x86_64` Universal Binary 压缩包及 SHA-256 校验文件到 `dist/`：

```sh
./release.sh
```

仓库中亦附带可直接用于 Homebrew Tap 的 Cask 模板：[`packaging/homebrew/ai-usage.rb`](packaging/homebrew/ai-usage.rb)。

## 开源协议与素材署名

本项目基于 [MIT License](LICENSE) 开源。

`assets/` 中的 Q 版角色立绘均为本项目以 MIT 协议发布的原创绘制素材，角色设定灵感致谢 ZipZipPipe 开放二创的社区 AI 娘形象（详见 [shuaizenge/ai-girls](https://github.com/shuaizenge/ai-girls)）。

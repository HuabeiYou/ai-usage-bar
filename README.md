# AI Usage

**English** | [简体中文](README.zh-CN.md)

A lightweight, native macOS menu bar app for tracking **Codex**, **Claude Code**, and **Antigravity** subscription quotas, pacing, and local API-equivalent analytics.

Built in **100% pure Swift 6** (macOS 14+, zero Xcode project, zero SwiftPM packages, zero Python dependency, ~28 MB memory footprint).

<p align="center">
  <img src="screenshots/hero.png" alt="AI Usage menu bar popover showing Usage quotas and 7-day Analytics" width="880" />
</p>

> [!IMPORTANT]
> **100% Local & TOS-Safe (Zero Ban Risk):** Unlike tools that extract OAuth tokens, browser cookies, or Keychain credentials to call undocumented APIs, **AI Usage never touches credentials**. It only invokes the official `codex`, `claude`, and `agy` CLIs and reads local logs already on your Mac. Zero user data is ever uploaded; indexed history is stored in an unencrypted local SQLite file you own. ([Details ↓](#privacy--tos-safety))

## Features

- **Live Quota & Pacing**: Shows remaining session and weekly quotas, reset countdowns, weekly pace markers/forecasts, and expiring Codex free-reset credits. Tools that aren't installed or signed in are hidden automatically.
- **Compact Menu Bar Modes**: Choose between **All tools** (`X 82  C 61  A 38`), **Lowest** (`A 38%`), or **Icon only** (tinted gauge icon) in Settings — ideal for notched MacBooks.
- **Quota-Reactive Chibi Avatars (Optional)**: 12 custom MIT-licensed character states (`Happy`, `Busy`, `Dizzy`, `Depleted`) that reflect each tool's remaining quota at a glance — or toggle **Character avatars** off in Settings for a minimal, compact layout.
- **English & Simplified Chinese UI**: Automatically follows your macOS system language, with instant live switching (`System` / `English` / `简体中文`) in Settings.
- **Quota Notifications**: Optional native macOS alerts (off by default, deduplicated once per reset cycle) for low quota (`≤10%` or depleted), quota resets after hitting `0%`, and expiring Codex free-reset credits.
- **Built-in Analytics (7d / 30d / 90d)**: See API-equivalent value, total tokens, cache hit rates and per-model breakdowns. Local SQLite indexing (`~/.local/share/ai-usage/usage.sqlite`) preserves history when a CLI prunes its logs.
- **Automatic Pricing Catalog**: Syncs model pricing from LiteLLM and `models.dev` with ETag caching, with local overrides in `~/.config/ai-usage/prices.json`.
- **Keyboard Shortcuts**: `⌘R` refresh, `⌘,` settings, `⌘1`/`⌘2`/`⌘3` switch 7d/30d/90d in Analytics, `Esc` / `⌘[` return to Usage, `⌘W` close, `⌘Q` quit. Drag the popover to detach it as a floating window.

<details>
<summary>Preview all 12 quota-reactive chibi avatar states</summary>
<p align="center">
  <img src="screenshots/avatars.png" alt="12 MIT-licensed chibi avatar states across Happy, Busy, Dizzy, and Depleted quotas" width="760" />
</p>
</details>

## Install

Requires **macOS 14 (Sonoma) or later** (Apple Silicon & Intel Universal Binary).

### Option 1: Build from source (recommended — no Gatekeeper warning)

Requires Xcode Command Line Tools (`xcode-select --install`).

```sh
git clone https://github.com/HuabeiYou/ai-usage-bar.git
cd ai-usage-bar
./build.sh
open "$HOME/Applications/AI Usage.app"
```

### Option 2: Download prebuilt Universal Binary

1. Download `AI-Usage-v1.0-macos-universal.zip` from [GitHub Releases](https://github.com/HuabeiYou/ai-usage-bar/releases).
2. Unzip and move **AI Usage.app** to `/Applications`.
3. Because this free open-source build is ad-hoc signed (not notarized with a paid Apple Developer ID), remove macOS's download quarantine flag once before launching:

```sh
xattr -cr "/Applications/AI Usage.app"
open "/Applications/AI Usage.app"
```

### Option 3: Homebrew

```sh
brew install --cask huabeiyou/tap/ai-usage
xattr -cr "/Applications/AI Usage.app"
```

The `xattr` step is needed for the same reason as Option 2.

## Privacy & TOS Safety

Unlike some menu bar apps that extract your OAuth tokens, browser cookies, or Keychain credentials to call undocumented private APIs (which can risk ToS violations or account bans), **AI Usage never touches credentials of any kind**. It only runs the exact same official CLI commands you can run yourself in a terminal:

- `codex app-server` (`account/rateLimits/read`)
- `claude auth status` and `claude -p /usage`
- `agy usage --json` (with `agy -p /usage --output-format json` fallback)

On launch, it runs your login shell (`$SHELL -lic`) once to discover `PATH`, `CODEX_HOME`, and `CLAUDE_CONFIG_DIR` (without importing API keys) so CLIs installed via Homebrew, nvm, volta, fnm, bun, or mise are found.

Analytics are computed strictly offline from your local session logs (`~/.codex/sessions`, `~/.claude/projects`, `~/.gemini/antigravity*/brain`). The only network request AI Usage itself makes is downloading public model price lists from LiteLLM and `models.dev` — **zero personal data is ever uploaded**. Optional `zstd` (`brew install zstd`) enables reading archived Codex `.jsonl.zst` logs.

## FAQ

- **How fresh is Analytics when I open it?**
  The 7-day view shares the local log scan with Usage. It can show the results while quota requests are still running. When you open a report that's at least five minutes old, it refreshes in the background. Press **⌘R** in Analytics to rescan the selected period right away.
- **What does Tokens include?**
  Input plus output. Cache reads and writes count once as input. Reasoning already included in output counts once. Hover over the total to see the split, or select **Tokens** to rank models by volume. Unpriced usage, including Antigravity steps with no model name, counts toward tokens and is excluded from the API value estimate.
- **How do I check what was excluded from API value?**
  Hover over **API value** to see how many tokens Antigravity logged without a model name. These steps appear in the model breakdown with a dash for their value. A missing price for a named model still triggers a warning.
- **Why did my historical totals change after upgrading?**
  The app rechecks available Codex and Antigravity logs in the selected period. It counts Codex compactions even when the running counter does not change, and counts a response and its matching counter only once. Older entries whose logs have been removed remain in the index, but missing usage in those files cannot be recovered.
- **Why is a newly released model shown as "unpriced" (or slightly off)?**  
  Equivalent API value is calculated from the public LiteLLM and `models.dev` catalogs. When a brand-new model launches, upstream catalogs can lag briefly — click **Update** to refresh the catalog, or add custom prices/aliases in `~/.config/ai-usage/prices.json`.
- **Why doesn't my history go back further than a few weeks on first install?**  
  Vendor CLIs periodically prune old local logs, so logs deleted before you installed AI Usage cannot be recovered. From the moment AI Usage indexes a log, it is saved locally and **kept forever by default** (configurable in Settings).
- **Can I query or reuse the local usage database?**  
  Yes. `~/.local/share/ai-usage/usage.sqlite` is a plain, **unencrypted SQLite** file — you can inspect, query, or export it freely with any SQLite client.

## Configuration

Settings are managed from the in-app **Settings** pop-up (`⌘,`) and stored locally:

- `~/.config/ai-usage/settings.json` — interface language, menu bar display mode, optional character avatars toggle, notification preferences, and local history retention (`Forever` by default).
- `~/.config/ai-usage/prices.json` — optional custom model prices, aliases, and ignored models.
- `~/.local/share/ai-usage/usage.sqlite` — local incremental log index.

Run `./Tests/run.sh` on macOS to check the parsers, token totals and incremental indexing using temporary fixtures.

## Packaging a Release

To build a signed Universal Binary (`arm64` + `x86_64`) archive and SHA-256 checksum into `dist/`:

```sh
./release.sh
```

A ready-to-use Homebrew Cask template is also included at [`packaging/homebrew/ai-usage.rb`](packaging/homebrew/ai-usage.rb).

## License & Artwork Credits

Released under the [MIT License](LICENSE).

The custom chibi character sprites in `assets/` are original artwork released under this repository's MIT License, inspired by ZipZipPipe's open-for-recreation community AI-girl character concepts (see [shuaizenge/ai-girls](https://github.com/shuaizenge/ai-girls)).

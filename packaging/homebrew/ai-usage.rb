cask "ai-usage" do
  version "1.1"
  sha256 "8789eb4334b793745cece149b90fc686e2f809029938c4ff303ccd5c4941bbe9"

  url "https://github.com/HuabeiYou/ai-usage-bar/releases/download/v#{version}/AI-Usage-v#{version}-macos-universal.zip"
  name "AI Usage"
  desc "Native macOS menu bar app for Codex, Claude Code, and Antigravity quotas and analytics"
  homepage "https://github.com/HuabeiYou/ai-usage-bar"

  depends_on macos: ">= :sonoma"

  app "AI Usage.app"

  caveats <<~EOS
    AI Usage is ad-hoc signed (not notarized with an Apple Developer ID).
    If macOS blocks the first launch, run:
      xattr -cr "/Applications/AI Usage.app"
  EOS

  zap trash: [
    "~/.cache/ai-usage",
    "~/.config/ai-usage",
    "~/.local/share/ai-usage",
  ]
end

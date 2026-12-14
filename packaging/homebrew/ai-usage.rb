cask "ai-usage" do
  version "1.0"
  sha256 "39c9e315b6a0868a727b63a6579b64625a3928bb54993b4d0a5219315d6811c3"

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

cask "ccs" do
  version "2.1.1"
  sha256 "6ae5389db0fc1df35b4bda8defe6bc89f914a8e67a2571f7d2c10a9ff4b9ed76"
  url "https://github.com/alexamber/ccs/releases/download/v#{version}/CCS-#{version}-macos-universal.dmg"
  name "CCS"
  desc "Native macOS and terminal picker for Claude Code and Codex"
  homepage "https://github.com/alexamber/ccs"
  auto_updates true
  depends_on macos: :sonoma
  app "CCS.app"
  binary "#{appdir}/CCS.app/Contents/MacOS/ccs"
end

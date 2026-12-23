cask "ccs" do
  version "2.4.3"
  sha256 "f490114ae0333328e3bd9d16c2ebc5cda1df92aedb126d6881ef24d78d3a967f"
  url "https://github.com/alexamber/ccs/releases/download/v#{version}/CCS-#{version}-macos-universal.dmg"
  name "CCS"
  desc "Native macOS and terminal picker for Claude Code and Codex"
  homepage "https://github.com/alexamber/ccs"
  auto_updates true
  depends_on macos: :sonoma
  app "CCS.app"
  binary "#{appdir}/CCS.app/Contents/MacOS/ccs"
end

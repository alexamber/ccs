cask "ccs" do
  version "2.5.3"
  sha256 "21ec6d0e69196d4b41e81a61e83c165f01e6f7b774e99ad2dd2ad3ad6eff1b43"
  url "https://github.com/alexamber/ccs/releases/download/v#{version}/CCS-#{version}-macos-universal.dmg"
  name "CCS"
  desc "Native macOS and terminal picker for Claude Code and Codex"
  homepage "https://github.com/alexamber/ccs"
  auto_updates true
  depends_on macos: :sonoma
  app "CCS.app"
  binary "#{appdir}/CCS.app/Contents/MacOS/ccs"
end

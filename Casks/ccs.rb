cask "ccs" do
  version "2.1.0"
  sha256 "aa0d57d1f978cc1fbe5fdaa8a4ee8dc9ed696ded5578f8c99c9e197d1b148fe2"
  url "https://github.com/alexamber/ccs/releases/download/v#{version}/CCS-#{version}-macos-universal.dmg"
  name "CCS"
  desc "Native macOS and terminal picker for Claude Code and Codex"
  homepage "https://github.com/alexamber/ccs"
  auto_updates true
  depends_on macos: :sonoma
  app "CCS.app"
  binary "#{appdir}/CCS.app/Contents/MacOS/ccs"
end

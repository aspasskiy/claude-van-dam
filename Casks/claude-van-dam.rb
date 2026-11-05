cask "claude-van-dam" do
  version "1.1.2"
  sha256 "3c7d2471768483e31f164865e9b17a8446edae816400e1c2de2cbe95b20fa6c6"

  url "https://github.com/aspasskiy/claude-van-dam/releases/download/v#{version}/Claude-Van-Dam-#{version}.zip"
  name "Claude Van Dam"
  desc "Menu bar app to watch and switch between Claude Code accounts"
  homepage "https://github.com/aspasskiy/claude-van-dam"

  depends_on macos: :sonoma

  app "Claude Van Dam.app"

  # `uninstall` also runs on every upgrade: removing the LaunchAgent there would turn
  # Launch at Login off, and `delete:` always goes through sudo. The agent goes with zap.
  uninstall quit: "site.spasskiy.claude-van-dam"

  zap launchctl: "site.spasskiy.claude-van-dam",
      trash:     "~/Library/Preferences/site.spasskiy.claude-van-dam.plist"
end

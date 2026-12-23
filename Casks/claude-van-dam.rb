cask "claude-van-dam" do
  version "1.2.1"
  sha256 "19edbd9f67a013bb630a17e777c7e7154fca3cd0eaebed78b42f307abe5fa340"

  url "https://github.com/aspasskiy/claude-van-dam/releases/download/v#{version}/Claude-Van-Dam-#{version}.zip"
  name "Claude Van Dam"
  desc "Menu bar app to watch and switch between Claude Code accounts"
  homepage "https://github.com/aspasskiy/claude-van-dam"

  depends_on macos: :sonoma

  app "Claude Van Dam.app"

  # Up to 1.2.0 Launch at Login was a LaunchAgent that ran the binary directly and restarted it when
  # killed, so Gatekeeper blocked a fresh update in a loop. Make a leftover one open the app once
  # instead; the app replaces it with a login item when it starts.
  postflight_steps do
    if_path_exists "Library/LaunchAgents/site.spasskiy.claude-van-dam.plist", base: :home do
      run "/bin/launchctl",
          args:         ["remove", "site.spasskiy.claude-van-dam"],
          must_succeed: false,
          print_stderr: false
      write_file "Library/LaunchAgents/site.spasskiy.claude-van-dam.plist", <<~XML, base: :home, overwrite: true
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
        	<key>Label</key>
        	<string>site.spasskiy.claude-van-dam</string>
        	<key>ProgramArguments</key>
        	<array>
        		<string>/usr/bin/open</string>
        		<string>{{appdir}}/Claude Van Dam.app</string>
        	</array>
        	<key>RunAtLoad</key>
        	<true/>
        </dict>
        </plist>
      XML
    end
  end

  # `uninstall` also runs on every upgrade, so the old LaunchAgent goes with zap only.
  uninstall quit: "site.spasskiy.claude-van-dam"

  zap launchctl: "site.spasskiy.claude-van-dam",
      trash:     "~/Library/Preferences/site.spasskiy.claude-van-dam.plist"
end

cask "burner" do
  version "VERSION"
  sha256 "SHA256"

  url "https://github.com/johnsusek/burner-mac-desktops-mcp/releases/download/v#{version}/burner-#{version}.zip"
  name "Burner"
  desc "Background desktops for agents and UI tests, in extra user accounts"
  homepage "https://github.com/johnsusek/burner-mac-desktops-mcp"

  livecheck do
    url :url
    strategy :github_latest
  end

  depends_on macos: :sequoia

  binary "BurnerAgent.app/Contents/Helpers/burner"

  # Not an uninstall stanza, because upgrades run those too and this one needs sudo.
  zap delete: [
        "/Users/Shared/burner/owner-files",
        "/usr/local/libexec/burner",
      ],
      trash:  [
        "~/Library/Application Support/burner",
        "~/Library/Preferences/net.johnsolo.burner.plist",
      ]

  caveats <<~EOS
    Delete your burner accounts with `burner delete USER` before you uninstall.
  EOS
end

cask "jay-browser" do
  version "0.2.0"
  sha256 "dff2e78970bb7830c810ee913312ab914a5f1008542b42ac17e982bd36e6efc1"

  url "https://github.com/midhunprahash-ui/jay-browser/releases/download/v#{version}/Jay.zip"
  name "Jay"
  desc "Web browser that remembers what you read"
  homepage "https://github.com/midhunprahash-ui/jay-browser"

  depends_on macos: ">= :sequoia"

  app "Jay.app"

  zap trash: [
    "~/Library/Application Support/Jay",
    "~/Library/Caches/io.github.midhunprahash-ui.jay",
    "~/Library/HTTPStorages/io.github.midhunprahash-ui.jay",
    "~/Library/Preferences/io.github.midhunprahash-ui.jay.plist",
    "~/Library/WebKit/io.github.midhunprahash-ui.jay",
  ]

  caveats <<~EOS
    Jay is not notarised by Apple yet, so macOS stops it the first time.
    Open System Settings, Privacy & Security, and choose Open Anyway.
  EOS
end

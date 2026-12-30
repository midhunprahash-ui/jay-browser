cask "jay-browser" do
  version "0.1.1"
  sha256 "5fa15a78045aad9b0f46331feba237a49b8d477c965a6ede37e04d47f527fc2c"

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

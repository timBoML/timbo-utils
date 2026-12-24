cask "micguard" do
  version "1.1.0"
  sha256 "b2958b688e0aa9e6357d22a744d1ab6faffaaa829c6b849af381bb8a7dc5ece2"

  url "https://raw.githubusercontent.com/timBoML/timbo-utils/main/artifacts/BluetoothMicGuard-#{version}.zip"
  name "BluetoothMicGuard"
  desc "Menu bar toggle that keeps Bluetooth headphones in Hi-Fi A2DP mode"
  homepage "https://github.com/timBoML/timbo-utils"

  depends_on macos: ">= :sonoma"

  app "BluetoothMicGuard.app"

  postflight do
    system_command "/usr/bin/xattr",
                   args: ["-cr", "#{appdir}/BluetoothMicGuard.app"]
  end
end

cask "luma" do
  version "1.1.0"
  sha256 "53ee6d901199e2672909f5a5fba4dfd6ca473fd32d6d346b439695983536abdd"

  url "https://raw.githubusercontent.com/timBoML/timbo-utils/main/artifacts/Luma-#{version}.zip"
  name "Luma"
  desc "Menu bar display brightness controller"
  homepage "https://github.com/timBoML/timbo-utils"

  depends_on macos: ">= :sonoma"

  app "Luma.app"

  postflight do
    system_command "/usr/bin/xattr",
                   args: ["-cr", "#{appdir}/Luma.app"]
  end
end

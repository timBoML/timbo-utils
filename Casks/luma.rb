cask "luma" do
  version "1.0.0"
  sha256 "f5d1ca2a70eaff493e1fa8d7b6cbec6705cb78ed975a83964a9f4b9f04d79cd2"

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

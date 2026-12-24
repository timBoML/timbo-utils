#!/usr/bin/env bash
set -euo pipefail

# Publish any macOS .app to timBoML/timbo-utils as a Homebrew Cask.
# Usage:
#   ./scripts/publish-app.sh <path-to-.app> <version> "<description>" [cask-token]
#
# Example:
#   ./scripts/publish-app.sh ~/Applications/BluetoothMicGuard.app 1.2.0 "Menu bar Bluetooth Hi-Fi guard" micguard

if [ "$#" -lt 3 ]; then
  echo "Usage: $0 <path-to-.app> <version> \"<description>\" [cask-token]" >&2
  exit 1
fi

APP_PATH="${1%/}"
VERSION="$2"
DESC="$3"
APP_BASENAME="$(basename "$APP_PATH")"
APP_NAME="${APP_BASENAME%.app}"
CASK_TOKEN="${4:-$(echo "$APP_NAME" | tr '[:upper:]' '[:lower:]' | tr -cd 'a-z0-9-')}"

if [ ! -d "$APP_PATH" ] || [[ "$APP_BASENAME" != *.app ]]; then
  echo "Error: '$APP_PATH' must be a valid .app bundle." >&2
  exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
GITHUB_OWNER="timBoML"
REPO_NAME="timbo-utils"

ZIP_NAME="${APP_NAME}-${VERSION}.zip"
ZIP_PATH="$REPO_DIR/artifacts/$ZIP_NAME"
CASK_PATH="$REPO_DIR/Casks/${CASK_TOKEN}.rb"

mkdir -p "$REPO_DIR/artifacts" "$REPO_DIR/Casks"

echo "Packaging $APP_BASENAME -> artifacts/$ZIP_NAME..."
rm -f "$ZIP_PATH"
ditto -c -k --sequesterRsrc --keepParent "$APP_PATH" "$ZIP_PATH"

SHA256="$(shasum -a 256 "$ZIP_PATH" | awk '{print $1}')"
echo "SHA-256: $SHA256"

cat > "$CASK_PATH" << EOF
cask "${CASK_TOKEN}" do
  version "${VERSION}"
  sha256 "${SHA256}"

  url "https://raw.githubusercontent.com/${GITHUB_OWNER}/${REPO_NAME}/main/artifacts/${APP_NAME}-#{version}.zip"
  name "${APP_NAME}"
  desc "${DESC}"
  homepage "https://github.com/${GITHUB_OWNER}/${REPO_NAME}"

  depends_on macos: ">= :sonoma"

  app "${APP_BASENAME}"

  postflight do
    system_command "/usr/bin/xattr",
                   args: ["-cr", "#{appdir}/${APP_BASENAME}"]
  end
end
EOF

ruby -c "$CASK_PATH" >/dev/null

cd "$REPO_DIR"
git add "$ZIP_PATH" "$CASK_PATH"
git commit -m "Publish ${APP_NAME} ${VERSION}"
git push origin main

echo ""
echo "Published! On any MacBook, run:"
echo "  brew tap ${GITHUB_OWNER}/${REPO_NAME} https://github.com/${GITHUB_OWNER}/${REPO_NAME}"
echo "  brew install --cask ${CASK_TOKEN}"
echo "Or to update an existing install:"
echo "  brew update && brew upgrade --cask ${CASK_TOKEN}"

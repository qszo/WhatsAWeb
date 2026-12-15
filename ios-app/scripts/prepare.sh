#!/bin/bash
# Prepares everything the Xcode project needs. Run on your Mac from anywhere:
#   ./ios-app/scripts/prepare.sh
# 1) builds nodejs-project/  (the server + web page + production node_modules that get bundled into the app)
# 2) fetches Frameworks/NodeMobile.xcframework  (Node.js for iOS, from the nodejs-mobile project)
set -euo pipefail

NODEJS_MOBILE_VERSION="${NODEJS_MOBILE_VERSION:-v18.20.4}"

IOS_DIR="$(cd "$(dirname "$0")/.." && pwd)"
ROOT="$(cd "$IOS_DIR/.." && pwd)"
cd "$IOS_DIR"

command -v node >/dev/null || { echo "Node.js is required on the Mac to prepare the bundle (brew install node)."; exit 1; }
command -v npm  >/dev/null || { echo "npm is required (it comes with Node.js)."; exit 1; }

echo "==> Building nodejs-project/"
rm -rf nodejs-project
mkdir -p nodejs-project
cp "$ROOT/server.js" nodejs-project/server.js
cp "$ROOT/package.json" nodejs-project/package.json
cp -R "$ROOT/public" nodejs-project/public
(
  cd nodejs-project
  # Production dependencies only; optional packages (image tools with native code) are skipped.
  npm install --omit=dev --omit=optional --no-audit --no-fund
  rm -f package-lock.json
  # npm's .bin folders are symlinks to scripts; the app never uses them.
  find node_modules -type d -name .bin -prune -exec rm -rf {} +
)

echo "==> Checking for native add-ons (they cannot run inside an iOS app)"
NATIVE="$(find nodejs-project -name '*.node' | head -20)"
if [ -n "$NATIVE" ]; then
  echo "WARNING: these compiled add-ons were found and may break the build or signing:"
  echo "$NATIVE"
  echo "Remove the package that needs them, or delete the files if the package works without them."
else
  echo "None found."
fi

echo "==> Preparing NodeMobile.xcframework ($NODEJS_MOBILE_VERSION)"
mkdir -p Frameworks
if [ -d Frameworks/NodeMobile.xcframework ]; then
  echo "Already present, skipping download."
else
  ZIP_URL="https://github.com/nodejs-mobile/nodejs-mobile/releases/download/${NODEJS_MOBILE_VERSION}/nodejs-mobile-${NODEJS_MOBILE_VERSION}-ios.zip"
  TMP="$(mktemp -d)"
  if curl -fL --retry 2 -o "$TMP/nm.zip" "$ZIP_URL"; then
    unzip -q "$TMP/nm.zip" -d "$TMP/x"
    FW="$(find "$TMP/x" -name 'NodeMobile.xcframework' -maxdepth 4 | head -1)"
    if [ -n "$FW" ]; then
      cp -R "$FW" Frameworks/
      echo "Installed Frameworks/NodeMobile.xcframework"
    else
      echo "Downloaded the archive but found no NodeMobile.xcframework in it."
    fi
  else
    echo
    echo "Could not download automatically. Do this by hand instead:"
    echo "  1. Open https://github.com/nodejs-mobile/nodejs-mobile/releases"
    echo "  2. Download the iOS build for ${NODEJS_MOBILE_VERSION} (the zip with NodeMobile.xcframework)."
    echo "  3. Unzip it and put NodeMobile.xcframework in:  $IOS_DIR/Frameworks/"
  fi
  rm -rf "$TMP"
fi

echo
if [ -d Frameworks/NodeMobile.xcframework ]; then
  echo "Done. Next: cd ios-app && xcodegen generate && open LinkedChat.xcodeproj"
else
  echo "Almost done: add NodeMobile.xcframework as described above, then run: xcodegen generate"
fi

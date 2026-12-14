#!/bin/zsh
# Builds ReflectorLink.app (release, ad-hoc signed) into ./build.
# VERSION=1.2.0 stamps the bundle version (CI sets it from the release tag).
set -euo pipefail
cd "${0:A:h}/.."

swift build -c release --product ReflectorLink
BIN="$(swift build -c release --show-bin-path)/ReflectorLink"

APP=build/ReflectorLink.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/ReflectorLink"
cp Resources/Info.plist "$APP/Contents/Info.plist"
if [[ -n ${VERSION:-} ]]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$APP/Contents/Info.plist"
  /usr/libexec/PlistBuddy -c "Set :CFBundleVersion ${BUILD_NUMBER:-$VERSION}" "$APP/Contents/Info.plist"
fi

# Spoken announcements: ircDDBGateway's en_US.ambe (GPL-2.0).
AMBE=Resources/en_us.ambe
if [[ -f $AMBE ]]; then
  cp "$AMBE" "$APP/Contents/Resources/en_us.ambe"
else
  echo "note: en_us.ambe not found; spoken announcements disabled" >&2
fi

codesign --force --sign - --timestamp=none "$APP"
echo "Built $PWD/$APP"

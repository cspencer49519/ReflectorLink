#!/bin/bash
# Builds the GTK 4 app (release, Swift runtime linked statically) and packs
# dist/ReflectorLink-$VERSION-linux-$ARCH.tar.gz. Needs a Swift toolchain and libgtk-4-dev.
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION=${VERSION:-dev}
ARCH=$(uname -m)
swift build -c release --product reflectorlink --static-swift-stdlib
BIN="$(swift build -c release --show-bin-path)/reflectorlink"

NAME="ReflectorLink-$VERSION-linux-$ARCH"
STAGE="dist/$NAME"
rm -rf "$STAGE"
mkdir -p "$STAGE/bin" "$STAGE/share/reflectorlink" "$STAGE/share/applications"
install -m 755 "$BIN" "$STAGE/bin/reflectorlink"
strip "$STAGE/bin/reflectorlink"
# Spoken announcements: ircDDBGateway's en_US.ambe (GPL-2.0), found in ../share/reflectorlink.
if [[ -f Resources/en_us.ambe ]]; then
  install -m 644 Resources/en_us.ambe "$STAGE/share/reflectorlink/en_us.ambe"
fi
install -m 644 Resources/linux/reflectorlink.desktop "$STAGE/share/applications/"
install -m 644 LICENCE README.md "$STAGE/"
tar -C dist -czf "dist/$NAME.tar.gz" "$NAME"
echo "Packed dist/$NAME.tar.gz"

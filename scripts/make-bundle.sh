#!/bin/sh
# Assemble a local Rothwire Server.app from a release SwiftPM build.
# Requires Xcode (SwiftUI macros are not part of the CommandLineTools).
# Signing is ad-hoc; the app is meant for local use.
#
# Usage: scripts/make-bundle.sh [VERSION]
# Without VERSION the version is read from the VERSION file.
set -eu
cd "$(dirname "$0")/.."

VERSION="${1:-$(tr -d '[:space:]' < VERSION)}"
[ -n "$VERSION" ] || {
    printf 'make-bundle: could not determine version\n' >&2
    exit 1
}

APP_DIR="build/Rothwire Server.app"
[ -f Resources/RothwireServer.icns ] || {
    printf 'make-bundle: Resources/RothwireServer.icns fehlt (scripts/make-icon.sh ausführen)\n' >&2
    exit 1
}

swift build -c release --product RothwireServer
swift build -c release --product rothwire-serverd
swift build -c release --product rothwire-server

rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources/tools"
cp .build/release/RothwireServer "$APP_DIR/Contents/MacOS/RothwireServer"
cp .build/release/rothwire-serverd "$APP_DIR/Contents/MacOS/rothwire-serverd"
cp .build/release/rothwire-server "$APP_DIR/Contents/MacOS/rothwire-server"
cp Resources/Tools/wireguard-go Resources/Tools/wg "$APP_DIR/Contents/Resources/tools/"
cp Resources/Tools/LICENSE.wireguard-go Resources/Tools/LICENSE.wireguard-tools Resources/Tools/VERSIONS \
    "$APP_DIR/Contents/Resources/tools/"
chmod 755 "$APP_DIR/Contents/MacOS/RothwireServer" "$APP_DIR/Contents/MacOS/rothwire-serverd" \
    "$APP_DIR/Contents/MacOS/rothwire-server" \
    "$APP_DIR/Contents/Resources/tools/wireguard-go" "$APP_DIR/Contents/Resources/tools/wg"
cp Resources/RothwireServer.icns "$APP_DIR/Contents/Resources/RothwireServer.icns"
sed -e "s/\$(MARKETING_VERSION)/$VERSION/" \
    -e "s/\$(DEVELOPMENT_LANGUAGE)/de/" \
    Resources/Info.plist > "$APP_DIR/Contents/Info.plist"
plutil -lint "$APP_DIR/Contents/Info.plist"
codesign --force --sign - "$APP_DIR"
echo "Built $APP_DIR (version $VERSION, ad-hoc signiert)"

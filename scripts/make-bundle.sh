#!/bin/sh
# Assemble a local RemoteAccess.app from a release SwiftPM build.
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

APP_DIR="build/RemoteAccess.app"
[ -f Resources/RemoteAccess.icns ] || {
    printf 'make-bundle: Resources/RemoteAccess.icns fehlt (scripts/make-icon.sh ausführen)\n' >&2
    exit 1
}

swift build -c release --product RemoteAccess
swift build -c release --product remote-accessd
swift build -c release --product remote-access

rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources/tools"
cp .build/release/RemoteAccess "$APP_DIR/Contents/MacOS/RemoteAccess"
cp .build/release/remote-accessd "$APP_DIR/Contents/MacOS/remote-accessd"
cp .build/release/remote-access "$APP_DIR/Contents/MacOS/remote-access"
cp Resources/Tools/wireguard-go Resources/Tools/wg "$APP_DIR/Contents/Resources/tools/"
cp Resources/Tools/LICENSE.wireguard-go Resources/Tools/LICENSE.wireguard-tools Resources/Tools/VERSIONS \
    "$APP_DIR/Contents/Resources/tools/"
chmod 755 "$APP_DIR/Contents/MacOS/RemoteAccess" "$APP_DIR/Contents/MacOS/remote-accessd" \
    "$APP_DIR/Contents/MacOS/remote-access" \
    "$APP_DIR/Contents/Resources/tools/wireguard-go" "$APP_DIR/Contents/Resources/tools/wg"
cp Resources/RemoteAccess.icns "$APP_DIR/Contents/Resources/RemoteAccess.icns"
sed -e "s/\$(MARKETING_VERSION)/$VERSION/" \
    -e "s/\$(DEVELOPMENT_LANGUAGE)/de/" \
    Resources/Info.plist > "$APP_DIR/Contents/Info.plist"
plutil -lint "$APP_DIR/Contents/Info.plist"
codesign --force --sign - "$APP_DIR"
echo "Built $APP_DIR (version $VERSION, ad-hoc signiert)"

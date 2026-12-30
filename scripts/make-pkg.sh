#!/bin/sh
# Builds the Installer package (.pkg) from an assembled Rothwire Server.app.
# Run scripts/make-bundle.sh first.
#
# Usage: scripts/make-pkg.sh [VERSION] [APP_PATH] [OUTPUT_PKG]
# Umgebungsvariablen:
#   ROTHWIRE_USER  user whose state file the daemon reads (default: current user)
#   ROTHWIRE_USERS comma-separated users for the initial setup (default: ROTHWIRE_USER)
#   ROTHWIRE_INTERVAL check interval of the daemon in seconds (default: 5)
set -eu
cd "$(dirname "$0")/.."

fail() {
    printf 'make-pkg: %s\n' "$*" >&2
    exit 1
}

VERSION="${1:-$(tr -d '[:space:]' < VERSION)}"
APP="${2:-build/Rothwire Server.app}"
OUTPUT="${3:-build/RothwireServer-$VERSION.pkg}"
ROTHWIRE_USER="${ROTHWIRE_USER:-$(id -un)}"
ROTHWIRE_USERS="${ROTHWIRE_USERS:-$ROTHWIRE_USER}"
ROTHWIRE_INTERVAL="${ROTHWIRE_INTERVAL:-5}"
DAEMON_LABEL="dev.r0the.rothwire.serverd"

[ -n "$VERSION" ] || fail "could not determine version"
[ -d "$APP" ] || fail "app bundle not found: $APP (run scripts/make-bundle.sh first)"
[ -f "$APP/Contents/Info.plist" ] || fail "app bundle has no Info.plist: $APP"
[ -f Resources/dev.r0the.rothwire.serverd.plist.in ] || fail "missing launchd plist template"
[ -f Resources/Installer/postinstall.in ] || fail "missing postinstall template"
[ -f Resources/Installer/Distribution.xml.in ] || fail "missing Distribution.xml.in"

app_version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")
[ "$app_version" = "$VERSION" ] || fail "$APP is version $app_version, expected $VERSION"

stage=$(mktemp -d "${TMPDIR:-/tmp}/rothwire-server-pkg.XXXXXX")
trap 'rm -rf "$stage"' EXIT HUP INT TERM

mkdir -p "$stage/root/Applications" \
    "$stage/root/Library/PrivilegedHelperTools/rothwire-server/tools" \
    "$stage/root/Library/LaunchDaemons" \
    "$stage/scripts" "$stage/resources"

ditto "$APP" "$stage/root/Applications/Rothwire Server.app"
cp "$APP/Contents/Resources/tools/wireguard-go" "$APP/Contents/Resources/tools/wg" \
    "$APP/Contents/Resources/tools/LICENSE.wireguard-go" "$APP/Contents/Resources/tools/LICENSE.wireguard-tools" \
    "$APP/Contents/Resources/tools/VERSIONS" \
    "$stage/root/Library/PrivilegedHelperTools/rothwire-server/tools/"
chmod 755 "$stage/root/Library/PrivilegedHelperTools/rothwire-server/tools/wireguard-go" \
    "$stage/root/Library/PrivilegedHelperTools/rothwire-server/tools/wg"

sed -e "s/@USER@/$ROTHWIRE_USER/g" -e "s/@INTERVAL@/$ROTHWIRE_INTERVAL/g" \
    Resources/dev.r0the.rothwire.serverd.plist.in \
    > "$stage/root/Library/LaunchDaemons/$DAEMON_LABEL.plist"
chmod 644 "$stage/root/Library/LaunchDaemons/$DAEMON_LABEL.plist"
plutil -lint "$stage/root/Library/LaunchDaemons/$DAEMON_LABEL.plist" >/dev/null

sed -e "s/@USER@/$ROTHWIRE_USER/g" -e "s/@USERS@/$ROTHWIRE_USERS/g" \
    Resources/Installer/postinstall.in > "$stage/scripts/postinstall"
chmod 755 "$stage/scripts/postinstall"

pkgbuild \
    --root "$stage/root" \
    --identifier "dev.r0the.rothwire.server" \
    --version "$VERSION" \
    --scripts "$stage/scripts" \
    --ownership recommended \
    "$stage/rothwire-server-component.pkg"

sed "s/@VERSION@/$VERSION/g" Resources/Installer/Distribution.xml.in > "$stage/Distribution.xml"
sed "s/@VERSION@/$VERSION/g" Resources/Installer/welcome.html > "$stage/resources/welcome.html"
sed "s/@VERSION@/$VERSION/g" Resources/Installer/conclusion.html > "$stage/resources/conclusion.html"

mkdir -p "$(dirname "$OUTPUT")"
rm -f "$OUTPUT"
productbuild \
    --distribution "$stage/Distribution.xml" \
    --resources "$stage/resources" \
    --package-path "$stage" \
    "$OUTPUT" >/dev/null

printf 'Built %s (version %s, user %s, users %s, interval %ss)\n' \
    "$OUTPUT" "$VERSION" "$ROTHWIRE_USER" "$ROTHWIRE_USERS" "$ROTHWIRE_INTERVAL"

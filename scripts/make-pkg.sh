#!/bin/sh
# Builds the Installer package (.pkg) from an assembled RemoteAccess.app.
# Run scripts/make-bundle.sh first.
#
# Usage: scripts/make-pkg.sh [VERSION] [APP_PATH] [OUTPUT_PKG]
# Umgebungsvariablen:
#   RA_USER  Benutzer, dessen Zustandsdatei der Dienst liest (Standard: aktueller Benutzer)
#   RA_USERS Kommagetrennte Benutzer für die Erstkonfiguration (Standard: RA_USER)
#   RA_INTERVAL Prüfintervall des Dienstes in Sekunden (Standard: 5)
set -eu
cd "$(dirname "$0")/.."

fail() {
    printf 'make-pkg: %s\n' "$*" >&2
    exit 1
}

VERSION="${1:-$(tr -d '[:space:]' < VERSION)}"
APP="${2:-build/RemoteAccess.app}"
OUTPUT="${3:-build/RemoteAccess-$VERSION.pkg}"
RA_USER="${RA_USER:-$(id -un)}"
RA_USERS="${RA_USERS:-$RA_USER}"
RA_INTERVAL="${RA_INTERVAL:-5}"
DAEMON_LABEL="dev.wintermute.remote-accessd"

[ -n "$VERSION" ] || fail "could not determine version"
[ -d "$APP" ] || fail "app bundle not found: $APP (run scripts/make-bundle.sh first)"
[ -f "$APP/Contents/Info.plist" ] || fail "app bundle has no Info.plist: $APP"
[ -f Resources/dev.wintermute.remote-accessd.plist.in ] || fail "missing launchd plist template"
[ -f Resources/Installer/postinstall.in ] || fail "missing postinstall template"
[ -f Resources/Installer/Distribution.xml.in ] || fail "missing Distribution.xml.in"

app_version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")
[ "$app_version" = "$VERSION" ] || fail "$APP is version $app_version, expected $VERSION"

stage=$(mktemp -d "${TMPDIR:-/tmp}/remote-access-pkg.XXXXXX")
trap 'rm -rf "$stage"' EXIT HUP INT TERM

mkdir -p "$stage/root/Applications" \
    "$stage/root/Library/PrivilegedHelperTools/remote-access/tools" \
    "$stage/root/Library/LaunchDaemons" \
    "$stage/scripts" "$stage/resources"

ditto "$APP" "$stage/root/Applications/RemoteAccess.app"
cp "$APP/Contents/Resources/tools/wireguard-go" "$APP/Contents/Resources/tools/wg" \
    "$APP/Contents/Resources/tools/LICENSE.wireguard-go" "$APP/Contents/Resources/tools/LICENSE.wireguard-tools" \
    "$APP/Contents/Resources/tools/VERSIONS" \
    "$stage/root/Library/PrivilegedHelperTools/remote-access/tools/"
chmod 755 "$stage/root/Library/PrivilegedHelperTools/remote-access/tools/wireguard-go" \
    "$stage/root/Library/PrivilegedHelperTools/remote-access/tools/wg"

sed -e "s/@USER@/$RA_USER/g" -e "s/@INTERVAL@/$RA_INTERVAL/g" \
    Resources/dev.wintermute.remote-accessd.plist.in \
    > "$stage/root/Library/LaunchDaemons/$DAEMON_LABEL.plist"
plutil -lint "$stage/root/Library/LaunchDaemons/$DAEMON_LABEL.plist" >/dev/null

sed -e "s/@USER@/$RA_USER/g" -e "s/@USERS@/$RA_USERS/g" \
    Resources/Installer/postinstall.in > "$stage/scripts/postinstall"
chmod 755 "$stage/scripts/postinstall"

pkgbuild \
    --root "$stage/root" \
    --identifier "dev.wintermute.remote-access" \
    --version "$VERSION" \
    --scripts "$stage/scripts" \
    --ownership recommended \
    "$stage/remote-access-component.pkg"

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

printf 'Built %s (version %s, Benutzer %s, Benutzerliste %s, Intervall %ss)\n' \
    "$OUTPUT" "$VERSION" "$RA_USER" "$RA_USERS" "$RA_INTERVAL"

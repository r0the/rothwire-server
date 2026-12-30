#!/bin/sh
# Builds the Installer package (.pkg) from an assembled Rothwire Server.app.
# Run scripts/make-bundle.sh first.
#
# Usage: scripts/make-pkg.sh [VERSION] [APP_PATH] [OUTPUT_PKG]
# Umgebungsvariablen:
#   ROTHWIRE_USER  API owner; required unless ROTHWIRE_USERS is set
#   ROTHWIRE_USERS comma-separated users; first user is the fallback API owner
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
# Never implicitly use the build user as the API owner. An explicit owner or
# the first configured access user must identify the installation target.
if [ -z "${ROTHWIRE_USER:-}" ]; then
    if [ -n "${ROTHWIRE_USERS:-}" ]; then
        ROTHWIRE_USER="${ROTHWIRE_USERS%%,*}"
    else
        fail "ROTHWIRE_USER must be set explicitly"
    fi
fi
ROTHWIRE_USERS="${ROTHWIRE_USERS:-$ROTHWIRE_USER}"
ROTHWIRE_INTERVAL="${ROTHWIRE_INTERVAL:-5}"
DAEMON_LABEL="dev.r0the.rothwire.serverd"

# Template values are inserted into shell, plist, XML and HTML. Validate them
# before sed so no shell command substitution or markup can be introduced.
if ! printf '%s\n' "$ROTHWIRE_USER" | grep -Eq '^[A-Za-z_][A-Za-z0-9_.-]{0,63}$'; then
    fail "invalid ROTHWIRE_USER"
fi
if ! printf '%s\n' "$ROTHWIRE_USERS" | grep -Eq '^[A-Za-z_][A-Za-z0-9_.-]{0,63}(,[A-Za-z_][A-Za-z0-9_.-]{0,63})*$'; then
    fail "invalid ROTHWIRE_USERS"
fi
if ! printf '%s\n' "$ROTHWIRE_INTERVAL" | grep -Eq '^[1-9][0-9]{0,4}$' || [ "$ROTHWIRE_INTERVAL" -gt 86400 ]; then
    fail "invalid ROTHWIRE_INTERVAL"
fi
if ! printf '%s\n' "$VERSION" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+([.-][A-Za-z0-9.-]+)?$'; then
    fail "invalid VERSION"
fi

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

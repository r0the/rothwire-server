#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."

expect_rejection() {
    if "$@" >/dev/null 2>&1; then
        printf 'unexpected success: %s\n' "$*" >&2
        exit 1
    fi
}

grep -q '@OWNER@' Resources/dev.r0the.rothwire.serverd.plist.in
if grep -q '@USER@' Resources/dev.r0the.rothwire.serverd.plist.in Resources/Installer/postinstall.in; then
    printf 'unexpected fixed owner placeholder\n' >&2
    exit 1
fi

expect_rejection env ROTHWIRE_USERS='alice,$(id)' ./scripts/make-pkg.sh
expect_rejection env ROTHWIRE_INTERVAL='5;id' ./scripts/make-pkg.sh
expect_rejection ./scripts/make-pkg.sh '1.2.3</Distribution>'

printf 'make-pkg validation tests passed\n'

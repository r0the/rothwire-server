#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."

expect_rejection() {
    if "$@" >/dev/null 2>&1; then
        printf 'unexpected success: %s\n' "$*" >&2
        exit 1
    fi
}

expect_rejection env -u ROTHWIRE_USER -u ROTHWIRE_USERS ./scripts/make-pkg.sh
expect_rejection env ROTHWIRE_USER='$(id)' ./scripts/make-pkg.sh
expect_rejection env ROTHWIRE_USERS='alice,$(id)' ./scripts/make-pkg.sh
expect_rejection env ROTHWIRE_INTERVAL='5;id' ./scripts/make-pkg.sh
expect_rejection ./scripts/make-pkg.sh '1.2.3</Distribution>'

printf 'make-pkg validation tests passed\n'

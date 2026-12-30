#!/bin/sh
# Smoke tests for executable usage and argument handling.
# Run after: swift build --product rothwire-server --product rothwire-serverd
set -eu

cd "$(dirname "$0")/../.."

CLI=".build/debug/rothwire-server"
DAEMON=".build/debug/rothwire-serverd"
VERSION=$(tr -d '[:space:]' < VERSION)

if [ ! -x "$CLI" ] || [ ! -x "$DAEMON" ]; then
    swift build --product rothwire-server --product rothwire-serverd >/dev/null
fi

TMP_DIR=$(mktemp -d "${TMPDIR:-/tmp}/rothwire-cli-tests.XXXXXX")
trap 'rm -rf "$TMP_DIR"' EXIT HUP INT TERM

run() {
    set +e
    "$@" >"$TMP_DIR/stdout" 2>"$TMP_DIR/stderr"
    STATUS=$?
    set -e
}

fail() {
    printf 'CLI validation failed: %s\n' "$1" >&2
    printf 'exit: %s\nstdout:\n' "$STATUS" >&2
    cat "$TMP_DIR/stdout" >&2
    printf 'stderr:\n' >&2
    cat "$TMP_DIR/stderr" >&2
    exit 1
}

expect_status() {
    [ "$STATUS" -eq "$1" ] || fail "expected exit $1, got $STATUS"
}

expect_stdout() {
    grep -F "$1" "$TMP_DIR/stdout" >/dev/null || fail "missing stdout fragment: $1"
}

expect_stderr() {
    grep -F "$1" "$TMP_DIR/stderr" >/dev/null || fail "missing stderr fragment: $1"
}

expect_empty_stdout() {
    [ ! -s "$TMP_DIR/stdout" ] || fail "expected empty stdout"
}

expect_empty_stderr() {
    [ ! -s "$TMP_DIR/stderr" ] || fail "expected empty stderr"
}

for args in '' 'help' '--help' '-h'; do
    # shellcheck disable=SC2086
    run "$CLI" $args
    expect_status 0
    expect_stdout 'Aufrufe:'
    expect_empty_stderr
done

for args in 'version' '--version' '-v'; do
    # shellcheck disable=SC2086
    run "$CLI" $args
    expect_status 0
    expect_stdout "$VERSION"
    expect_empty_stderr
done

run "$CLI" 'not-a-command'
expect_status 1
expect_empty_stdout
expect_stderr 'Unbekannter Befehl'

run "$DAEMON"
expect_status 64
expect_empty_stdout
expect_stderr 'Aufruf:'

for args in '--help' '-h'; do
    # shellcheck disable=SC2086
    run "$DAEMON" $args
    expect_status 64
    expect_empty_stdout
    expect_stderr 'Aufruf:'
done

run "$DAEMON" '--not-an-option'
expect_status 64
expect_empty_stdout
expect_stderr 'unbekanntes Argument'

printf 'CLI and daemon usage validation passed\n'

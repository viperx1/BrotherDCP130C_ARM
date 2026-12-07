#!/usr/bin/env bats
# Tests for ensure_page_log() (PLAN_PRINTER_SIDE_FIXES.md §1).
# Bare `PageLogFormat` (no value) disables page_log silently; the fix writes
# exactly one CUPS-default format line, idempotently. Uses CUPSD_CONF override
# so no sudo/CUPS is touched.

load test_helper

DESIRED='PageLogFormat "%p %u %j %T %P %C %{job-billing} %{job-originating-host-name} %{job-name} %{media} %{sides}"'

setup() {
    setup_test_tmpdir
    DEBUG=1
    source_functions
    export CUPSD_CONF="$TEST_TMPDIR/cupsd.conf"
    unset CUPS_SSL_DIR
}

teardown() {
    teardown_test_tmpdir
    unset CUPSD_CONF
}

@test "replaces bare PageLogFormat with default format" {
    printf 'Listen localhost:631\nPageLogFormat\nLogLevel info\n' > "$TEST_TMPDIR/cupsd.conf"
    run ensure_page_log
    [[ "$status" -eq 0 ]]
    run grep -c '^PageLogFormat' "$TEST_TMPDIR/cupsd.conf"
    [[ "$output" == "1" ]]
    run grep -qxF -- "$DESIRED" "$TEST_TMPDIR/cupsd.conf"
    [[ "$status" -eq 0 ]]
}

@test "appends when PageLogFormat missing" {
    printf 'Listen localhost:631\nLogLevel info\n' > "$TEST_TMPDIR/cupsd.conf"
    run ensure_page_log
    [[ "$status" -eq 0 ]]
    run grep -c '^PageLogFormat ' "$TEST_TMPDIR/cupsd.conf"
    [[ "$output" == "1" ]]
}

@test "idempotent: no duplicate on re-run" {
    printf 'Listen localhost:631\nPageLogFormat\n' > "$TEST_TMPDIR/cupsd.conf"
    ensure_page_log
    ensure_page_log
    run grep -c '^PageLogFormat' "$TEST_TMPDIR/cupsd.conf"
    [[ "$output" == "1" ]]
    [[ "$output" != "2" ]]
}

@test "already correct is a no-op" {
    printf 'Listen localhost:631\n%s\n' "$DESIRED" > "$TEST_TMPDIR/cupsd.conf"
    run ensure_page_log
    [[ "$status" -eq 0 ]]
    [[ "$output" == *"already set"* ]]
    run grep -c '^PageLogFormat' "$TEST_TMPDIR/cupsd.conf"
    [[ "$output" == "1" ]]
}

@test "replaces wrong value and collapses duplicates" {
    printf 'PageLogFormat %%p %%u\nPageLogFormat\nPageLogFormat %%j\n' > "$TEST_TMPDIR/cupsd.conf"
    run ensure_page_log
    [[ "$status" -eq 0 ]]
    run grep -c '^PageLogFormat' "$TEST_TMPDIR/cupsd.conf"
    [[ "$output" == "1" ]]
    run grep -qxF -- "$DESIRED" "$TEST_TMPDIR/cupsd.conf"
    [[ "$status" -eq 0 ]]
}

@test "missing cupsd.conf warns but does not fail" {
    rm -f "$TEST_TMPDIR/cupsd.conf"
    run ensure_page_log
    [[ "$status" -eq 0 ]]
    [[ "$output" == *"not found"* ]]
}

@test "setup_persistent_logging calls ensure_page_log" {
    run bash -c "grep -n 'ensure_page_log' '$SCRIPT'"
    [[ "$status" -eq 0 ]]
}

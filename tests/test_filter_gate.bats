#!/usr/bin/env bats
# Tests for ensure_filter_ready() (PLAN_PRINTER_SIDE_FIXES.md §6).
# Post-install gate before cupsaccept: the filter must exist AND be
# executable, and `cupsd -t` must pass. Either failure returns 1 so the
# caller never opens the queue. sudo/cupsd are stubbed (no root/CUPS).

load test_helper

setup() {
    setup_test_tmpdir
    DEBUG=1
    source_functions
    # Passthrough sudo: run the command unprivileged.
    sudo() { "$@"; }
    export -f sudo
    # Healthy cupsd stub by default; individual tests override.
    cupsd() { [[ "$1" == "-t" ]] && return 0; return 0; }
    export -f cupsd
    printf '#!/bin/sh\nexit 0\n' > "$TEST_TMPDIR/fakefilter"
    chmod +x "$TEST_TMPDIR/fakefilter"
}

teardown() {
    teardown_test_tmpdir
    unset -f sudo cupsd 2>/dev/null || true
}

@test "ready filter + cupsd -t OK passes" {
    run ensure_filter_ready "$TEST_TMPDIR/fakefilter"
    [[ "$status" -eq 0 ]]
    [[ "$output" == *"ready"* ]]
    [[ "$output" == *"syntax OK"* ]]
}

@test "missing filter fails and refuses cupsaccept" {
    run ensure_filter_ready "$TEST_TMPDIR/nope"
    [[ "$status" -eq 1 ]]
    [[ "$output" == *"cupsaccept skipped"* ]]
}

@test "non-executable filter fails" {
    chmod -x "$TEST_TMPDIR/fakefilter"
    run ensure_filter_ready "$TEST_TMPDIR/fakefilter"
    [[ "$status" -eq 1 ]]
}

@test "cupsd -t failure fails the gate" {
    cupsd() { return 1; }
    export -f cupsd
    run ensure_filter_ready "$TEST_TMPDIR/fakefilter"
    [[ "$status" -eq 1 ]]
    [[ "$output" == *"cupsaccept skipped"* ]]
}

@test "cupsd absent skips syntax check but passes" {
    unset -f cupsd
    mkdir -p "$TEST_TMPDIR/emptybin"
    old_path="$PATH"
    PATH="$TEST_TMPDIR/emptybin"
    run ensure_filter_ready "$TEST_TMPDIR/fakefilter"
    status="$status"
    PATH="$old_path"
    [[ "$status" -eq 0 ]]
    [[ "$output" == *"skipping syntax check"* ]]
}

@test "falls through to second candidate path" {
    printf '#!/bin/sh\nexit 0\n' > "$TEST_TMPDIR/second"
    chmod +x "$TEST_TMPDIR/second"
    run ensure_filter_ready "$TEST_TMPDIR/nope" "$TEST_TMPDIR/second"
    [[ "$status" -eq 0 ]]
    [[ "$output" == *"$TEST_TMPDIR/second"* ]]
}

@test "configure_printer gates both queue-open paths" {
    run bash -c "grep -c 'ensure_filter_ready || return 1' '$SCRIPT'"
    [[ "$status" -eq 0 ]]
    [[ "$output" == "2" ]]
}

@test "gate sits before cupsaccept in both paths" {
    run bash -c "grep -n 'ensure_filter_ready || return 1\|sudo cupsaccept' '$SCRIPT'"
    [[ "$status" -eq 0 ]]
    first_gate=$(echo "$output" | grep 'ensure_filter_ready' | head -n 1 | cut -d: -f1)
    first_accept=$(echo "$output" | grep 'cupsaccept' | head -n 1 | cut -d: -f1)
    [[ "$first_gate" -lt "$first_accept" ]]
}

#!/usr/bin/env bats
# Tests for the ErrorPolicy recovery docs (PLAN_PRINTER_SIDE_FIXES.md §5).
# retry-job is INTENTIONAL (jobs survive paper-out - proven 2026-12-07 when
# a jammed job completed alone after the jam was cleared), so the fix is
# documentation only: README recovery procedure + verify_queue.sh pointer.
# No installer change: ErrorPolicy stays retry-job (stop-printer only if a
# backend-failure loop is ever seen in the wild - zero hits to date).

load test_helper

setup() {
    setup_test_tmpdir
    DEBUG=1
    source_functions
}

teardown() {
    teardown_test_tmpdir
}

@test "README documents cancel + cupsenable recovery" {
    run grep -q 'cancel -a Brother_DCP_130C' "$PROJECT_ROOT/README.md"
    [[ "$status" -eq 0 ]]
    run grep -q 'cupsenable Brother_DCP_130C' "$PROJECT_ROOT/README.md"
    [[ "$status" -eq 0 ]]
}

@test "README explains retry-job is intentional (paper-out)" {
    run grep -q 'ErrorPolicy retry-job' "$PROJECT_ROOT/README.md"
    [[ "$status" -eq 0 ]]
    run grep -qi 'paper-out/jam' "$PROJECT_ROOT/README.md"
    [[ "$status" -eq 0 ]]
}

@test "README warns to wait on stalls, cancel only wedged jobs" {
    run grep -qi 'check paper/jam' "$PROJECT_ROOT/README.md"
    [[ "$status" -eq 0 ]]
    run grep -q 'Only `cancel -a`' "$PROJECT_ROOT/README.md"
    [[ "$status" -eq 0 ]]
}

@test "verify_queue.sh header carries the recovery note" {
    run grep -q 'ErrorPolicy retry-job is intentional' "$PROJECT_ROOT/verify_queue.sh"
    [[ "$status" -eq 0 ]]
    run grep -q 'cupsenable' "$PROJECT_ROOT/verify_queue.sh"
    [[ "$status" -eq 0 ]]
}

@test "installer does NOT switch ErrorPolicy to stop-printer" {
    run grep -qi 'stop-printer' "$SCRIPT"
    [[ "$status" -ne 0 ]]
}

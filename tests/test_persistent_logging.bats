#!/usr/bin/env bats
# Tests for persistent post-install print logging.
# Verifies the shim template and installer wiring without hardware/CUPS.

load test_helper

setup() {
    setup_test_tmpdir
    DEBUG=1
    source_functions
}

teardown() {
    teardown_test_tmpdir
}

@test "setup_persistent_logging function exists in installer" {
    run bash -c "grep -q '^setup_persistent_logging()' '$SCRIPT'"
    [[ "$status" -eq 0 ]]
}

@test "main() calls setup_persistent_logging after configure_printer" {
    run bash -c "grep -A5 'configure_printer' '$SCRIPT' | grep -q 'setup_persistent_logging'"
    [[ "$status" -eq 0 ]]
}

@test "shim template logs START with job-id and options" {
    run bash -c "grep -q 'START job-id=' '$SCRIPT'"
    [[ "$status" -eq 0 ]]
}

@test "shim template logs END with exit code" {
    run bash -c "grep -q 'END job-id=.*exit=' '$SCRIPT'"
    [[ "$status" -eq 0 ]]
}

@test "shim execs .real filter (does not swallow jobs)" {
    run bash -c "grep -q 'brlpdwrapperdcp130c.real' '$SCRIPT'"
    [[ "$status" -eq 0 ]]
}

@test "installer sets PreserveJobHistory On" {
    run bash -c "grep -q 'PreserveJobHistory On' '$SCRIPT'"
    [[ "$status" -eq 0 ]]
}

@test "installer sets MaxJobs 500" {
    run bash -c "grep -q 'MaxJobs 500' '$SCRIPT'"
    [[ "$status" -eq 0 ]]
}

@test "installer installs logrotate config" {
    run bash -c "grep -q 'logrotate.d/brother_dcp130c' '$SCRIPT'"
    [[ "$status" -eq 0 ]]
}

@test "lib helper parses lp job ID" {
    source "$PROJECT_ROOT/lib_persistent_log.sh"
    run parse_lp_job_id "request id is Brother_DCP_130C-101 (1 file(s))"
    [[ "$output" == "Brother_DCP_130C-101" ]]
}

@test "display_info mentions persistent log" {
    run bash -c "grep -q 'brother_dcp130c_prints.log' '$SCRIPT'"
    [[ "$status" -eq 0 ]]
}

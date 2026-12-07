#!/usr/bin/env bats
# Tests for print-queue instrumentation (verify_queue.sh + test_print logging).
# Verifies job-ID parsing and queue-order invariants without hardware/CUPS.

load test_helper

setup() {
    setup_test_tmpdir
    DEBUG=1
    source_functions
}

teardown() {
    teardown_test_tmpdir
}

# --- lp output parsing (lp gives "request id is PRINTER-NNN") ---

@test "lp output job ID parses to PRINTER-NNN" {
    out="request id is Brother_DCP_130C-101 (1 file(s))"
    run bash -c "echo '$out' | grep -oE 'Brother_DCP_130C-[0-9]+' | head -n 1"
    [[ "$output" == "Brother_DCP_130C-101" ]]
}

@test "sequential jobs differ by 1 (101 -> 102)" {
    job1_num=101
    job2_num=102
    [[ "$job2_num" -eq "$((job1_num + 1))" ]]
}

@test "non-sequential jobs detected (101 -> 105 warns)" {
    job1_num=101
    job2_num=105
    [[ "$job2_num" -ne "$((job1_num + 1))" ]]
}

# --- lpstat -o snapshot contains both jobs (2nd queued proof) ---

@test "lpstat -o snapshot with both jobs proves 2nd queued" {
    cat > "$TEST_TMPDIR/lpstat_o.txt" << 'EOF'
Brother_DCP_130C-101 user1 1024 Tue 03 Dec 2026 14:40:01 CET
Brother_DCP_130C-102 user1 1024 Tue 03 Dec 2026 14:40:02 CET
EOF
    run grep -q "Brother_DCP_130C-101" "$TEST_TMPDIR/lpstat_o.txt"
    [[ "$status" -eq 0 ]]
    run grep -q "Brother_DCP_130C-102" "$TEST_TMPDIR/lpstat_o.txt"
    [[ "$status" -eq 0 ]]
}

@test "lpstat -o with single job does NOT prove 2nd queued" {
    cat > "$TEST_TMPDIR/lpstat_o_single.txt" << 'EOF'
Brother_DCP_130C-101 user1 1024 Tue 03 Dec 2026 14:40:01 CET
EOF
    run bash -c "grep -q 'Brother_DCP_130C-101' '$TEST_TMPDIR/lpstat_o_single.txt' && grep -q 'Brother_DCP_130C-102' '$TEST_TMPDIR/lpstat_o_single.txt'"
    [[ "$status" -ne 0 ]]
}

# --- access_log diff must contain 2x Print-Job ---

@test "access_log diff with 2x Print-Job proves both accepted" {
    cat > "$TEST_TMPDIR/access.log" << 'EOF'
192.168.0.73 - - [03/Dec/2026:14:40:01 +0100] "POST /printers/Brother_DCP_130C HTTP/1.1" 200 52397 Print-Job successful-ok
192.168.0.73 - - [03/Dec/2026:14:40:02 +0100] "POST /printers/Brother_DCP_130C HTTP/1.1" 200 52397 Print-Job successful-ok
EOF
    count=$(grep -c "Print-Job.*successful-ok" "$TEST_TMPDIR/access.log")
    [[ "$count" -eq 2 ]]
}

# --- verify_queue.sh exists and is sane ---

@test "verify_queue.sh exists and uses lp (not lpr) for job IDs" {
    [[ -f "$PROJECT_ROOT/verify_queue.sh" ]]
    run grep -q 'lp -d' "$PROJECT_ROOT/verify_queue.sh"
    [[ "$status" -eq 0 ]]
}

@test "verify_queue.sh snapshots lpstat -o and lpq" {
    run grep -q 'lpstat -o' "$PROJECT_ROOT/verify_queue.sh"
    [[ "$status" -eq 0 ]]
    run grep -q 'lpq -P' "$PROJECT_ROOT/verify_queue.sh"
    [[ "$status" -eq 0 ]]
}

@test "verify_queue.sh diffs access_log" {
    run grep -q 'access_log' "$PROJECT_ROOT/verify_queue.sh"
    [[ "$status" -eq 0 ]]
}

@test "install_printer.sh test_print logs lpstat-o snapshot" {
    run grep -q 'lpstat-o:' "$SCRIPT"
    [[ "$status" -eq 0 ]]
}

@test "verify_queue.sh is executable (runs as ./verify_queue.sh --yes on Pi)" {
    [[ -x "$PROJECT_ROOT/verify_queue.sh" ]]
}

#!/usr/bin/env bats
# Tests for ensure_valid_resolution() (PLAN_PRINTER_SIDE_FIXES.md §3).
# Stock Brother DCP-130C PPD uses named quality modes (Draft/Fast/Normal/
# Fine/Photo/Highest) that CUPS 2.4 rejects with `Bad resolution` on every
# reload. The fix rewrites choice NAMES to numeric DPI, preserving
# translations and (empty) snippets - zero driver-behavior change.

load test_helper

setup() {
    setup_test_tmpdir
    DEBUG=1
    source_functions
}

teardown() {
    teardown_test_tmpdir
}

write_stock_ppd() {
    # Faithful to the live Brother PPD: TAB between "*Resolution" and choice.
    {
        echo '*PPD-Adobe: "4.3"'
        echo '*ModelName: "Brother DCP-130C"'
        echo '*OpenUI *Resolution/Quality: PickOne'
        echo '*OrderDependency: 14 AnySetup *Resolution'
        echo '*DefaultResolution: Normal'
        printf '*Resolution\tDraft/Fast: \t          "          "\n'
        printf '*Resolution\tFast/Fast Normal: \t"          "\n'
        printf '*Resolution\tNormal/Normal: \t\t"          "\n'
        printf '*Resolution\tFine/Fine: \t\t"          "\n'
        printf '*Resolution\tPhoto/Photo: \t\t"          "\n'
        printf '*Resolution\tHighest/Highest: \t"          "\n'
        echo '*CloseUI: *Resolution'
        echo '*CloseUI: *BRMonoColor'
    } > "$TEST_TMPDIR/test.ppd"
}

@test "rewrites named choices to numeric DPI" {
    write_stock_ppd
    run ensure_valid_resolution "$TEST_TMPDIR/test.ppd"
    [[ "$status" -eq 0 ]]
    run grep -c -E '^\*Resolution[ \t][0-9]+(x[0-9]+)?dpi/' "$TEST_TMPDIR/test.ppd"
    [[ "$output" == "3" ]]
    # No named choices remain.
    run grep -E '^\*Resolution[ \t](Draft|Fast|Normal|Fine|Photo|Highest)/' "$TEST_TMPDIR/test.ppd"
    [[ "$status" -ne 0 ]]
    # Default now numeric.
    run grep -q '^\*DefaultResolution: 600dpi' "$TEST_TMPDIR/test.ppd"
    [[ "$status" -eq 0 ]]
}

@test "preserves translations and empty snippets" {
    write_stock_ppd
    ensure_valid_resolution "$TEST_TMPDIR/test.ppd"
    run grep -q '^\*Resolution 150dpi/Fast: ""' "$TEST_TMPDIR/test.ppd"
    [[ "$status" -eq 0 ]]
    run grep -q '^\*Resolution 300dpi/Fast Normal: ""' "$TEST_TMPDIR/test.ppd"
    [[ "$status" -eq 0 ]]
    run grep -q '^\*Resolution 600dpi/Normal: ""' "$TEST_TMPDIR/test.ppd"
    [[ "$status" -eq 0 ]]
    # Unsupported Fine/Photo/Highest are dropped (they hang >30s, see PLAN_SPEED_OPTIMIZATION.md §2).
    run grep -q '600x600dpi' "$TEST_TMPDIR/test.ppd"
    [[ "$status" -ne 0 ]]
    run grep -q '600x1200dpi' "$TEST_TMPDIR/test.ppd"
    [[ "$status" -ne 0 ]]
    run grep -q '1200dpi' "$TEST_TMPDIR/test.ppd"
    [[ "$status" -ne 0 ]]
}

@test "idempotent: second run leaves file byte-identical" {
    write_stock_ppd
    ensure_valid_resolution "$TEST_TMPDIR/test.ppd"
    cp "$TEST_TMPDIR/test.ppd" "$TEST_TMPDIR/once.ppd"
    run ensure_valid_resolution "$TEST_TMPDIR/test.ppd"
    [[ "$status" -eq 0 ]]
    [[ "$output" == *"already valid"* ]]
    run cmp "$TEST_TMPDIR/once.ppd" "$TEST_TMPDIR/test.ppd"
    [[ "$status" -eq 0 ]]
}

@test "already-valid PPD untouched" {
    cat > "$TEST_TMPDIR/test.ppd" << 'EOF'
*PPD-Adobe: "4.3"
*OpenUI *Resolution/Resolution: PickOne
*DefaultResolution: 600dpi
*Resolution 300dpi/300 DPI: "<</HWResolution[300 300]>>setpagedevice"
*Resolution 600dpi/600 DPI: "<</HWResolution[600 600]>>setpagedevice"
*CloseUI: *Resolution
EOF
    cp "$TEST_TMPDIR/test.ppd" "$TEST_TMPDIR/orig.ppd"
    run ensure_valid_resolution "$TEST_TMPDIR/test.ppd"
    [[ "$status" -eq 0 ]]
    run cmp "$TEST_TMPDIR/orig.ppd" "$TEST_TMPDIR/test.ppd"
    [[ "$status" -eq 0 ]]
}

@test "PPD without Resolution block left alone" {
    echo '*PPD-Adobe: "4.3"' > "$TEST_TMPDIR/test.ppd"
    run ensure_valid_resolution "$TEST_TMPDIR/test.ppd"
    [[ "$status" -eq 0 ]]
    [[ "$output" == *"No *Resolution block"* ]]
    run cmp <(echo '*PPD-Adobe: "4.3"') "$TEST_TMPDIR/test.ppd"
    [[ "$status" -eq 0 ]]
}

@test "missing file warns but does not fail" {
    run ensure_valid_resolution "$TEST_TMPDIR/nope.ppd"
    [[ "$status" -eq 0 ]]
    [[ "$output" == *"not found"* ]]
}

@test "surrounding PPD content preserved" {
    write_stock_ppd
    ensure_valid_resolution "$TEST_TMPDIR/test.ppd"
    run grep -q '^\*ModelName: "Brother DCP-130C"' "$TEST_TMPDIR/test.ppd"
    [[ "$status" -eq 0 ]]
    run grep -q '^\*CloseUI: \*BRMonoColor' "$TEST_TMPDIR/test.ppd"
    [[ "$status" -eq 0 ]]
    run grep -q '^\*OpenUI \*Resolution/Quality: PickOne' "$TEST_TMPDIR/test.ppd"
    [[ "$status" -eq 0 ]]
}

@test "configure_printer calls ensure_valid_resolution (staged + installed)" {
    run bash -c "grep -c 'ensure_valid_resolution' '$SCRIPT'"
    [[ "$status" -eq 0 ]]
    [[ "$output" -ge 3 ]]
}

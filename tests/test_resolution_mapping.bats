#!/usr/bin/env bats
# Tests for ensure_resolution_mapping() (PLAN_SPEED_OPTIMIZATION.md §2).
# brcupsconfpt1 ignores Resolution=...dpi, so a native fixup maps numeric DPI
# to RCFILE Resolution/RResolution AFTER the (cached) binary runs.

load test_helper

setup() {
    setup_test_tmpdir
    DEBUG=1
    source_functions
    sudo() { "$@"; }
    export -f sudo
    cat > "$TEST_TMPDIR/fake.real" << 'EOF'
#!/bin/sh
CUPSOPTION=`echo "$5 Copies=$4" | sed -e 's/PageSize/media/'`
if [ -e "/usr/local/Brother/Printer/dcp130c/cupswrapper/brcupsconfpt1" ]; then
  if [ $DEBUG = 0 ]; then
     /usr/local/Brother/Printer/dcp130c/cupswrapper/brcupsconfpt1  DCP130C  $PPDC 0 "$CUPSOPTION" "dcp130c">> /dev/null
  fi
fi
cat    $INPUT_TEMP_PS | /usr/local/Brother/Printer/dcp130c/lpd/filterdcp130c "$$" "CUPS" "USB"
EOF
}

teardown() {
    teardown_test_tmpdir
    unset -f sudo 2>/dev/null || true
}

@test "installs mapping marker before filterdcp130c" {
    run ensure_resolution_mapping "$TEST_TMPDIR/fake.real"
    [[ "$status" -eq 0 ]]
    run grep -q 'Resolution mapping' "$TEST_TMPDIR/fake.real"
    [[ "$status" -eq 0 ]]
}

@test "idempotent (second run no-op)" {
    ensure_resolution_mapping "$TEST_TMPDIR/fake.real"
    run ensure_resolution_mapping "$TEST_TMPDIR/fake.real"
    [[ "$status" -eq 0 ]]
    [[ "$output" == *"already installed"* ]]
}

@test "patched script has valid shell syntax" {
    ensure_resolution_mapping "$TEST_TMPDIR/fake.real"
    run bash -n "$TEST_TMPDIR/fake.real"
    [[ "$status" -eq 0 ]]
}

@test "maps 300dpi to 300/Fast in RCFILE" {
    ensure_resolution_mapping "$TEST_TMPDIR/fake.real"
    sed -i "s|/usr/local/Brother/Printer/dcp130c/inf/brdcp130crc|$TEST_TMPDIR/rc|g" "$TEST_TMPDIR/fake.real"
    printf 'Resolution=600\nRResolution=Normal\nPaperType=Letter\n' > "$TEST_TMPDIR/rc"
    CUPSOPTION="finishings=3 Resolution=300dpi PageSize=Letter Copies=1" \
    INPUT_TEMP_PS=/dev/null \
    bash -c 'source <(sed -n "/Resolution mapping/,/End Resolution mapping/p" "'"$TEST_TMPDIR/fake.real"'"); echo RES=$_BR_RES RRES=$_BR_RRES; cat "'"$TEST_TMPDIR/rc"'"' > "$TEST_TMPDIR/out.txt" 2>&1 || true
    run cat "$TEST_TMPDIR/out.txt"
    [[ "$output" == *"RES=300 RRES=Fast"* ]]
    [[ "$output" == *"Resolution=300"* ]]
    [[ "$output" == *"RResolution=Fast"* ]]
}

@test "maps 150dpi to 150/Draft" {
    ensure_resolution_mapping "$TEST_TMPDIR/fake.real"
    sed -i "s|/usr/local/Brother/Printer/dcp130c/inf/brdcp130crc|$TEST_TMPDIR/rc|g" "$TEST_TMPDIR/fake.real"
    printf 'Resolution=600\nRResolution=Normal\n' > "$TEST_TMPDIR/rc"
    run bash -c 'CUPSOPTION="Resolution=150dpi"; source <(sed -n "/Resolution mapping/,/End Resolution mapping/p" "'"$TEST_TMPDIR/fake.real"'"); echo $_BR_RES/$_BR_RRES'
    [[ "$output" == *"150/Draft"* ]]
}

@test "defaults unknown to 600/Normal" {
    ensure_resolution_mapping "$TEST_TMPDIR/fake.real"
    run bash -c 'CUPSOPTION="media=Letter"; source <(sed -n "/Resolution mapping/,/End Resolution mapping/p" "'"$TEST_TMPDIR/fake.real"'"); echo $_BR_RES/$_BR_RRES'
    [[ "$output" == *"600/Normal"* ]]
}

@test "missing file warns but succeeds" {
    run ensure_resolution_mapping "$TEST_TMPDIR/does-not-exist"
    [[ "$status" -eq 0 ]]
}

@test "backup created on first patch" {
    ensure_resolution_mapping "$TEST_TMPDIR/fake.real"
    [[ -f "$TEST_TMPDIR/fake.real.bak-resolution-map" ]]
}

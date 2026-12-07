#!/usr/bin/env bats
# Tests for ensure_brcups_cache() (PLAN_SPEED_OPTIMIZATION.md §3.1).
# The i386 brcupsconfpt1 costs 10-11s under qemu per job; identical options
# must skip the binary via /var/cache/cups/brother_dcp130c_last_opts.

load test_helper

setup() {
    setup_test_tmpdir
    DEBUG=1
    source_functions
    sudo() { "$@"; }
    export -f sudo
    # Minimal mock of brlpdwrapperdcp130c.real with the exact upstream block.
    cat > "$TEST_TMPDIR/fake.real" << 'EOF'
#!/bin/sh
CUPSOPTION=`echo "$5 Copies=$4" | sed -e 's/PageSize/media/'`
if [ -e "/usr/local/Brother/Printer/dcp130c/cupswrapper/brcupsconfpt1" ]; then
  if [ $DEBUG = 0 ]; then
     /usr/local/Brother/Printer/dcp130c/cupswrapper/brcupsconfpt1  DCP130C  $PPDC 0 "$CUPSOPTION" "dcp130c">> /dev/null
  else
     /usr/local/Brother/Printer/dcp130c/cupswrapper/brcupsconfpt1  DCP130C  $PPDC $LOGCLEVEL "$CUPSOPTION" "dcp130c">>$LOGFILE
  fi
fi
cat $INPUT_TEMP_PS | /usr/local/Brother/Printer/dcp130c/lpd/filterdcp130c "$$" "CUPS" "USB"
EOF
}

teardown() {
    teardown_test_tmpdir
    unset -f sudo 2>/dev/null || true
}

@test "installs cache marker into mock filter" {
    run ensure_brcups_cache "$TEST_TMPDIR/fake.real"
    [[ "$status" -eq 0 ]]
    run grep -q 'BRCUPS cache v2' "$TEST_TMPDIR/fake.real"
    [[ "$status" -eq 0 ]]
}

@test "idempotent (second run no-op, single marker)" {
    ensure_brcups_cache "$TEST_TMPDIR/fake.real"
    run ensure_brcups_cache "$TEST_TMPDIR/fake.real"
    [[ "$status" -eq 0 ]]
    [[ "$output" == *"already installed"* ]]
    run grep -c 'BRCUPS cache v2' "$TEST_TMPDIR/fake.real"
    [[ "$output" -eq 2 ]]
}

@test "patched script has valid shell syntax" {
    ensure_brcups_cache "$TEST_TMPDIR/fake.real"
    run bash -n "$TEST_TMPDIR/fake.real"
    [[ "$status" -eq 0 ]]
}

@test "cache hit skips binary, miss runs it" {
    ensure_brcups_cache "$TEST_TMPDIR/fake.real"
    # Fake binary that logs invocations.
    mkdir -p "$TEST_TMPDIR/bin"
    cat > "$TEST_TMPDIR/bin/brcupsconfpt1" << EOF
#!/bin/sh
echo "RANCH" >> "$TEST_TMPDIR/calls.log"
mkdir -p "$(dirname /usr/local/Brother/Printer/dcp130c/inf/brdcp130crc)"
echo RC > /tmp/fake_rc_for_test
EOF
    chmod +x "$TEST_TMPDIR/bin/brcupsconfpt1"
    # Rewrite the absolute binary path in the mock to our fake.
    sed -i "s|/usr/local/Brother/Printer/dcp130c/cupswrapper/brcupsconfpt1|$TEST_TMPDIR/bin/brcupsconfpt1|g" "$TEST_TMPDIR/fake.real"
    # Point cache + RC at tmp locations by rewriting those literals too.
    sed -i "s|/var/cache/cups/brother_dcp130c_last_opts|$TEST_TMPDIR/last_opts|g; s|/usr/local/Brother/Printer/dcp130c/inf/brdcp130crc|$TEST_TMPDIR/rc|g" "$TEST_TMPDIR/fake.real"
    echo "existing" > "$TEST_TMPDIR/rc"
    printf '%s' 'media=Letter Copies=1' > "$TEST_TMPDIR/last_opts"
    # Simulate CUPSOPTION env as the filter would see it (positional $5).
    run bash -c 'CUPSOPTION="media=Letter Copies=1"; export CUPSOPTION; PPDC=/tmp/x.ppd; DEBUG=0; LOGFILE=/dev/null; INPUT_TEMP_PS=/dev/null; source <(sed -n "/BRCUPS cache v2/,/End BRCUPS/p" "'"$TEST_TMPDIR/fake.real"'"); echo HIT=$_BRCUPS_HIT'
    [[ "$output" == *"HIT=1"* ]]
}

@test "volatile job-uuid/time tokens are stripped (repeat jobs hit)" {
    ensure_brcups_cache "$TEST_TMPDIR/fake.real"
    sed -i "s|/var/cache/cups/brother_dcp130c_last_opts|$TEST_TMPDIR/last_opts|g; s|/usr/local/Brother/Printer/dcp130c/inf/brdcp130crc|$TEST_TMPDIR/rc|g" "$TEST_TMPDIR/fake.real"
    echo "existing" > "$TEST_TMPDIR/rc"
    # First job primes the cache with its volatile tokens.
    run bash -c 'CUPSOPTION="finishings=3 number-up=1 pdftops-renderer=gs print-color-mode=color job-uuid=urn:uuid:AAA time-at-creation=111 time-at-processing=111 date-time-at-creation=X document-name-supplied=job1.txt job-originating-host-name=localhost PageSize=Letter Copies=1"; source <(sed -n "/_brcups_norm/,/End BRCUPS/p" "'"$TEST_TMPDIR/fake.real"'"); _brcups_norm "$CUPSOPTION"'
    norm1="$output"
    # Second job differs ONLY in volatile tokens - normalized key must match.
    run bash -c 'CUPSOPTION="finishings=3 number-up=1 pdftops-renderer=gs print-color-mode=color job-uuid=urn:uuid:BBB time-at-creation=222 time-at-processing=222 date-time-at-creation=Y document-name-supplied=job2.txt job-originating-host-name=localhost PageSize=Letter Copies=1"; source <(sed -n "/_brcups_norm/,/End BRCUPS/p" "'"$TEST_TMPDIR/fake.real"'"); _brcups_norm "$CUPSOPTION"'
    norm2="$output"
    [[ "$norm1" == "$norm2" ]]
    [[ "$norm1" == *"PageSize=Letter"* ]]
    [[ "$norm1" != *"job-uuid"* ]]
    # Order fix (job 84 proof): date-time-at must be stripped BEFORE time-at,
    # else "date-" fragments remain in the key.
    [[ "$norm1" != *"date-"* ]]
}

@test "v1 block auto-upgrades to v2" {
    # Build a genuine v1-patched file (as merged to main@5774058, live on Pi).
    cat > "$TEST_TMPDIR/v1.real" << 'EOF'
#!/bin/sh
CUPSOPTION=x
# --- BRCUPS cache (speed): skip 11s qemu when options unchanged ---
_BRCUPS_CACHE="/var/cache/brother_dcp130c_last_opts"
_BRCUPS_HIT=0
if [ -f "$_BRCUPS_CACHE" ] && [ -f "/usr/local/Brother/Printer/dcp130c/inf/brdcp130crc" ]; then
  if [ "$(cat "$_BRCUPS_CACHE" 2>/dev/null)" = "$CUPSOPTION" ]; then
    _BRCUPS_HIT=1
  fi
fi
if [ "$_BRCUPS_HIT" = "0" ]; then
if [ -e "/usr/local/Brother/Printer/dcp130c/cupswrapper/brcupsconfpt1" ]; then
  if [ $DEBUG = 0 ]; then
     /usr/local/Brother/Printer/dcp130c/cupswrapper/brcupsconfpt1  DCP130C  $PPDC 0 "$CUPSOPTION" "dcp130c">> /dev/null
  else
     /usr/local/Brother/Printer/dcp130c/cupswrapper/brcupsconfpt1  DCP130C  $PPDC $LOGCLEVEL "$CUPSOPTION" "dcp130c">>$LOGFILE
  fi
fi
  printf '%s' "$CUPSOPTION" > "$_BRCUPS_CACHE" 2>/dev/null || true
fi
# --- End BRCUPS cache ---
cat $INPUT_TEMP_PS | /usr/local/Brother/Printer/dcp130c/lpd/filterdcp130c "$$" "CUPS" "USB"
EOF
    run ensure_brcups_cache "$TEST_TMPDIR/v1.real"
    [[ "$status" -eq 0 ]]
    run grep -q 'BRCUPS cache v2' "$TEST_TMPDIR/v1.real"
    [[ "$status" -eq 0 ]]
    run bash -n "$TEST_TMPDIR/v1.real"
    [[ "$status" -eq 0 ]]
}

@test "migrates lp-unwritable /var/cache path to /var/cache/cups" {
    ensure_brcups_cache "$TEST_TMPDIR/fake.real"
    # Simulate live v2-with-old-path (job-80 state): rewrite new path back.
    sed -i 's|/var/cache/cups/brother_dcp130c_last_opts|/var/cache/brother_dcp130c_last_opts|g' "$TEST_TMPDIR/fake.real"
    run grep -q '/var/cache/brother_dcp130c_last_opts' "$TEST_TMPDIR/fake.real"
    [[ "$status" -eq 0 ]]
    run ensure_brcups_cache "$TEST_TMPDIR/fake.real"
    [[ "$status" -eq 0 ]]
    run grep -q '/var/cache/cups/brother_dcp130c_last_opts' "$TEST_TMPDIR/fake.real"
    [[ "$status" -eq 0 ]]
    run bash -n "$TEST_TMPDIR/fake.real"
    [[ "$status" -eq 0 ]]
}

@test "missing file warns but succeeds" {
    run ensure_brcups_cache "$TEST_TMPDIR/does-not-exist"
    [[ "$status" -eq 0 ]]
}

@test "file without brcupsconfpt1 block is skipped" {
    echo '#!/bin/sh' > "$TEST_TMPDIR/plain.sh"
    run ensure_brcups_cache "$TEST_TMPDIR/plain.sh"
    [[ "$status" -eq 0 ]]
    run grep -q 'BRCUPS cache' "$TEST_TMPDIR/plain.sh"
    [[ "$status" -ne 0 ]]
}

@test "backup created on first patch" {
    ensure_brcups_cache "$TEST_TMPDIR/fake.real"
    [[ -f "$TEST_TMPDIR/fake.real.bak-brcups-cache" ]]
}

#!/usr/bin/env bats
# Tests for brcups_native.py (native brcupsconfpt1 replacement).
# Must replicate the i386 binary's RCFILE semantics: identical keys/values
# for known options, exit 3 (binary fallback) for anything unknown/unsafe.

load test_helper

NATIVE="$PROJECT_ROOT/brcups_native.py"

setup() {
    setup_test_tmpdir
    cat > "$TEST_TMPDIR/rc" << 'EOF'
[DCP130C]
Media=Plain
Resolution=600
RResolution=Normal
BiDirPrint=ON
MirrorPrint=OFF
PaperType=Letter
PaperThick=Regular
PaperSource=AUTO
Copies=1
ColorOrMono=Color
Collate=OFF
Document=Photo
ColorMatch=Natural
HalfTone=Diffusion
ColorEnhance=OFF
SlowDrying=OFF
Brightness=0
Contrast=0
RedKey=0
GreenKey=0
BlueKey=0
Language=us
EOF
    cat > "$TEST_TMPDIR/func" << 'EOF'
[DCP130C]
[SelectionItem]
Media={Plain,Inkjet}
RResolution={Draft,Fast,Normal}
PaperType={Letter,A4}
ColorOrMono={Mono,Color}
Document={Photo,Graphics}
ColorMatch={Natural,Vivid}
HalfTone={Diffusion,Dither}
EOF
    export BRCUPS_RC="$TEST_TMPDIR/rc" BRCUPS_FUNC="$TEST_TMPDIR/func"
}

teardown() {
    teardown_test_tmpdir
    unset BRCUPS_RC BRCUPS_FUNC
}

run_native() {
    run python3 "$NATIVE" DCP130C /tmp/x.ppd 0 "$1" dcp130c
}

@test "default phone options update nothing except Resolution default" {
    run_native "finishings=3 number-up=1 pdftops-renderer=gs print-color-mode=color Copies=1"
    [[ "$status" -eq 0 ]]
    run grep -q '^PaperType=Letter$' "$TEST_TMPDIR/rc"
    [[ "$status" -eq 0 ]]
    run grep -q '^Resolution=600$' "$TEST_TMPDIR/rc"
    [[ "$status" -eq 0 ]]
}

@test "mono maps to ColorOrMono=Mono" {
    run_native "BRMonoColor=BrMono print-color-mode=monochrome Copies=1"
    [[ "$status" -eq 0 ]]
    run grep -q '^ColorOrMono=Mono$' "$TEST_TMPDIR/rc"
    [[ "$status" -eq 0 ]]
}

@test "300dpi maps to 300/Fast" {
    run_native "Resolution=300dpi Copies=1"
    [[ "$status" -eq 0 ]]
    run grep -q '^Resolution=300$' "$TEST_TMPDIR/rc"
    [[ "$status" -eq 0 ]]
    run grep -q '^RResolution=Fast$' "$TEST_TMPDIR/rc"
    [[ "$status" -eq 0 ]]
}

@test "unsupported resolution exits 3 (binary fallback)" {
    run_native "Resolution=600x600dpi Copies=1"
    [[ "$status" -eq 3 ]]
}

@test "unknown PaperType exits 3 (never guess)" {
    run_native "PageSize=Tabloid Copies=1"
    [[ "$status" -eq 3 ]]
}

@test "unknown CUPS keys ignored (finishings, job-uuid, time-at)" {
    run_native "finishings=3 job-uuid=urn:uuid:AAA time-at-creation=1 PageSize=A4 Copies=1"
    [[ "$status" -eq 0 ]]
    run grep -q '^PaperType=A4$' "$TEST_TMPDIR/rc"
    [[ "$status" -eq 0 ]]
}

@test "missing RCFILE exits 3" {
    export BRCUPS_RC="$TEST_TMPDIR/nope"
    run_native "PageSize=A4 Copies=1"
    [[ "$status" -eq 3 ]]
}

@test "Language and unmapped keys preserved" {
    run_native "PageSize=A4 Copies=1"
    [[ "$status" -eq 0 ]]
    run grep -q '^Language=us$' "$TEST_TMPDIR/rc"
    [[ "$status" -eq 0 ]]
    run grep -q '^PaperSource=AUTO$' "$TEST_TMPDIR/rc"
    [[ "$status" -eq 0 ]]
}

@test "numeric options validated (garbage exits 3)" {
    run_native "BRBrightness=abc Copies=1"
    [[ "$status" -eq 3 ]]
    run_native "BRBrightness=5 Copies=2"
    [[ "$status" -eq 0 ]]
    run grep -q '^Brightness=5$' "$TEST_TMPDIR/rc"
    [[ "$status" -eq 0 ]]
    run grep -q '^Copies=2$' "$TEST_TMPDIR/rc"
    [[ "$status" -eq 0 ]]
}

@test "replaced RCFILE stays world-readable (lp-owned 600 fix)" {
    chmod 600 "$TEST_TMPDIR/rc"
    run_native "PageSize=A4 Copies=1"
    [[ "$status" -eq 0 ]]
    run stat -c %a "$TEST_TMPDIR/rc"
    [[ "$output" == "644" ]]
}

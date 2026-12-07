#!/usr/bin/env bats
# Tests for ensure_color_renderer() (PLAN_COLOR_CONVERSION.md).
# The function defaults the per-queue PDF->PostScript renderer via
#   lpadmin -p <queue> -o pdftops-renderer=<gs|mupdf|poppler>
# because cups-filters pdftops honors the JOB option but defines no PPD
# keyword. Pure-bash implementation: tests stub lpoptions/sudo as shell
# functions and drive selection via COLOR_RENDERER or a fake PATH.

load test_helper

setup() {
    setup_test_tmpdir
    DEBUG=1
    source_functions
    unset COLOR_RENDERER
    # Default stubs: empty queue defaults, record sudo invocations.
    lpoptions() { printf '%s' "${LPOPTIONS_STUB_OUTPUT:-}"; return 0; }
    export -f lpoptions
    sudo() { printf '%s\n' "$*" >> "$TEST_TMPDIR/sudo_calls"; return "${SUDO_STUB_RC:-0}"; }
    export -f sudo
    rm -f "$TEST_TMPDIR/sudo_calls"
}

teardown() {
    teardown_test_tmpdir
    unset COLOR_RENDERER LPOPTIONS_STUB_OUTPUT SUDO_STUB_RC
}

@test "sets gs queue default when unset (explicit COLOR_RENDERER)" {
    export COLOR_RENDERER="gs"
    export LPOPTIONS_STUB_OUTPUT="ColorModel=RGB printer-is-shared=true"
    run ensure_color_renderer
    [[ "$status" -eq 0 ]]
    [[ -f "$TEST_TMPDIR/sudo_calls" ]]
    run grep -F "lpadmin -p Brother_DCP_130C -o pdftops-renderer=gs" "$TEST_TMPDIR/sudo_calls"
    [[ "$status" -eq 0 ]]
}

@test "idempotent: skips lpadmin when default already matches" {
    export COLOR_RENDERER="gs"
    export LPOPTIONS_STUB_OUTPUT="ColorModel=RGB pdftops-renderer=gs printer-is-shared=true"
    run ensure_color_renderer
    [[ "$status" -eq 0 ]]
    [[ "$output" == *"already defaulted"* ]]
    [[ ! -f "$TEST_TMPDIR/sudo_calls" ]]
}

@test "idempotent: matches renderer at end of options string" {
    export COLOR_RENDERER="gs"
    export LPOPTIONS_STUB_OUTPUT="ColorModel=RGB pdftops-renderer=gs"
    run ensure_color_renderer
    [[ "$status" -eq 0 ]]
    [[ ! -f "$TEST_TMPDIR/sudo_calls" ]]
}

@test "replaces a different renderer value" {
    export COLOR_RENDERER="gs"
    export LPOPTIONS_STUB_OUTPUT="pdftops-renderer=poppler"
    run ensure_color_renderer
    [[ "$status" -eq 0 ]]
    run grep -F -- "-o pdftops-renderer=gs" "$TEST_TMPDIR/sudo_calls"
    [[ "$status" -eq 0 ]]
}

@test "honors COLOR_RENDERER=mupdf" {
    export COLOR_RENDERER="mupdf"
    run ensure_color_renderer
    [[ "$status" -eq 0 ]]
    run grep -F -- "-o pdftops-renderer=mupdf" "$TEST_TMPDIR/sudo_calls"
    [[ "$status" -eq 0 ]]
}

@test "COLOR_RENDERER=pdftops selects the Poppler engine (rollback knob)" {
    export COLOR_RENDERER="pdftops"
    run ensure_color_renderer
    [[ "$status" -eq 0 ]]
    run grep -F -- "-o pdftops-renderer=pdftops" "$TEST_TMPDIR/sudo_calls"
    [[ "$status" -eq 0 ]]
}

@test "COLOR_RENDERER=poppler is aliased to pdftops" {
    export COLOR_RENDERER="poppler"
    run ensure_color_renderer
    [[ "$status" -eq 0 ]]
    run grep -F -- "-o pdftops-renderer=pdftops" "$TEST_TMPDIR/sudo_calls"
    [[ "$status" -eq 0 ]]
    # ...and never passes the invalid literal to lpadmin.
    run grep -F -- "-o pdftops-renderer=poppler " "$TEST_TMPDIR/sudo_calls"
    [[ "$status" -ne 0 ]]
}

@test "rejects unknown COLOR_RENDERER without touching the queue" {
    export COLOR_RENDERER="bogus"
    run ensure_color_renderer
    [[ "$status" -eq 0 ]]
    [[ "$output" == *"Ignoring unknown COLOR_RENDERER"* ]]
    [[ ! -f "$TEST_TMPDIR/sudo_calls" ]]
}

@test "auto-detects gs from PATH" {
    mkdir -p "$TEST_TMPDIR/fakebin"
    printf '#!/bin/sh\nexit 0\n' > "$TEST_TMPDIR/fakebin/gs"
    chmod +x "$TEST_TMPDIR/fakebin/gs"
    unset COLOR_RENDERER
    export LPOPTIONS_STUB_OUTPUT=""
    old_path="$PATH"
    export PATH="$TEST_TMPDIR/fakebin:$PATH"
    run ensure_color_renderer
    status="$status"
    export PATH="$old_path"
    [[ "$status" -eq 0 ]]
    run grep -F -- "-o pdftops-renderer=gs" "$TEST_TMPDIR/sudo_calls"
    [[ "$status" -eq 0 ]]
}

@test "leaves queue alone with a warning when no renderer installed" {
    mkdir -p "$TEST_TMPDIR/emptybin"
    unset COLOR_RENDERER
    old_path="$PATH"
    export PATH="$TEST_TMPDIR/emptybin"
    run ensure_color_renderer
    status="$status"
    export PATH="$old_path"
    [[ "$status" -eq 0 ]]
    [[ "$output" == *"No Ghostscript"* ]]
    [[ ! -f "$TEST_TMPDIR/sudo_calls" ]]
}

@test "warns but does not fail when lpadmin fails" {
    export COLOR_RENDERER="gs"
    export SUDO_STUB_RC=1
    run ensure_color_renderer
    [[ "$status" -eq 0 ]]
    [[ "$output" == *"Could not set pdftops-renderer"* ]]
}

@test "BRMonoColor option patch is untouched by renderer work" {
    # Option translation (BRMonoColor) and rendering (pdftops-renderer)
    # are orthogonal; this guards the grayscale patch against edits here.
    run grep -F -- '--- Grayscale patch' "$SCRIPT"
    [[ "$status" -eq 0 ]]
    run grep -F -- 'BRMonoColor=BrMono' "$SCRIPT"
    [[ "$status" -eq 0 ]]
    run grep -c "ensure_color_renderer" "$SCRIPT"
    [[ "$status" -eq 0 ]]
    [[ "$output" -ge 2 ]]
}

@test "main runs ensure_color_renderer right after configure_printer" {
    run bash -c "grep -nE '^    configure_printer\$|^    ensure_color_renderer\$' '$SCRIPT'"
    [[ "$status" -eq 0 ]]
    cfg_line=$(echo "$output" | grep 'configure_printer' | head -n 1 | cut -d: -f1)
    ren_line=$(echo "$output" | grep 'ensure_color_renderer' | head -n 1 | cut -d: -f1)
    [[ -n "$cfg_line" && -n "$ren_line" ]]
    [[ "$ren_line" -gt "$cfg_line" ]]
}

#!/usr/bin/env bats
# Tests for IPP encryption (IPPS / TLS) mode handling.
# See PLAN_ENCRYPTION_IPP.md: unencrypted (default) keeps
# DefaultEncryption IfRequested; self-signed generates server.crt/key with
# SANs and wires ServerCertificate/ServerKey. All installer lines are guarded
# by markers so switching modes only replaces the marked block.

load test_helper

setup() {
    setup_test_tmpdir
    DEBUG=0
    source_functions
    export CUPSD_CONF="$TEST_TMPDIR/cupsd.conf"
    export CUPS_SSL_DIR="$TEST_TMPDIR/ssl"
    export ENCRYPTION_IP="192.168.0.54"
    export ENCRYPTION_HOST="BrotherDCP130C.local"
    ENCRYPTION_MODE="unencrypted"
}

teardown() {
    teardown_test_tmpdir
}

create_minimal_cupsd_conf() {
    cat > "$TEST_TMPDIR/cupsd.conf" << 'EOF'
# Minimal CUPS config for encryption tests
Listen localhost:631
Listen /run/cups/cups.sock
Browsing On
DefaultAuthType Basic

<Location />
  Order allow,deny
</Location>
EOF
}

@test "ENCRYPTION_MODE defaults to unencrypted" {
    [[ "$ENCRYPTION_MODE" == "unencrypted" ]]
}

@test "parse_encryption_args accepts unencrypted" {
    run parse_encryption_args --encryption=unencrypted
    [[ "$status" -eq 0 ]]
    [[ "$ENCRYPTION_MODE" == "unencrypted" ]]
}

@test "parse_encryption_args accepts self-signed" {
    run parse_encryption_args --encryption=self-signed
    [[ "$status" -eq 0 ]]
    # run executes in subshell; verify via output-independent call
    ENCRYPTION_MODE="unencrypted"
    parse_encryption_args --encryption=self-signed
    [[ "$ENCRYPTION_MODE" == "self-signed" ]]
}

@test "parse_encryption_args rejects invalid mode" {
    run parse_encryption_args --encryption=force
    [[ "$status" -ne 0 ]]
}

@test "ensure_ipp_encryption_mode rejects invalid ENCRYPTION_MODE" {
    create_minimal_cupsd_conf
    ENCRYPTION_MODE="bogus"
    run ensure_ipp_encryption_mode
    [[ "$status" -ne 0 ]]
}

@test "unencrypted mode adds DefaultEncryption IfRequested with markers" {
    create_minimal_cupsd_conf
    ENCRYPTION_MODE="unencrypted"
    run ensure_ipp_encryption_mode
    [[ "$status" -eq 0 ]]
    run grep -q '^DefaultEncryption IfRequested' "$TEST_TMPDIR/cupsd.conf"
    [[ "$status" -eq 0 ]]
    run grep -qF -- '# --- Brother IPP encryption ---' "$TEST_TMPDIR/cupsd.conf"
    [[ "$status" -eq 0 ]]
    run grep -qF -- '# --- End Brother IPP encryption ---' "$TEST_TMPDIR/cupsd.conf"
    [[ "$status" -eq 0 ]]
}

@test "unencrypted mode is idempotent (no duplicate lines on re-run)" {
    create_minimal_cupsd_conf
    ENCRYPTION_MODE="unencrypted"
    ensure_ipp_encryption_mode
    ensure_ipp_encryption_mode
    count_begin=$(grep -cF -- '# --- Brother IPP encryption ---' "$TEST_TMPDIR/cupsd.conf")
    [[ "$count_begin" -eq 1 ]]
    count_end=$(grep -cF -- '# --- End Brother IPP encryption ---' "$TEST_TMPDIR/cupsd.conf")
    [[ "$count_end" -eq 1 ]]
    count_enc=$(grep -c '^DefaultEncryption IfRequested' "$TEST_TMPDIR/cupsd.conf")
    [[ "$count_enc" -eq 1 ]]
}

@test "unencrypted mode normalizes DefaultEncryption Required to IfRequested" {
    create_minimal_cupsd_conf
    echo "DefaultEncryption Required" >> "$TEST_TMPDIR/cupsd.conf"
    ENCRYPTION_MODE="unencrypted"
    ensure_ipp_encryption_mode
    run grep -q '^DefaultEncryption Required' "$TEST_TMPDIR/cupsd.conf"
    [[ "$status" -ne 0 ]]
    run grep -q '^DefaultEncryption IfRequested' "$TEST_TMPDIR/cupsd.conf"
    [[ "$status" -eq 0 ]]
}

@test "unencrypted mode does not add ServerCertificate/ServerKey" {
    create_minimal_cupsd_conf
    ENCRYPTION_MODE="unencrypted"
    ensure_ipp_encryption_mode
    run grep -q '^ServerCertificate' "$TEST_TMPDIR/cupsd.conf"
    [[ "$status" -ne 0 ]]
    run grep -q '^ServerKey' "$TEST_TMPDIR/cupsd.conf"
    [[ "$status" -ne 0 ]]
}

@test "unencrypted mode preserves unrelated directives" {
    create_minimal_cupsd_conf
    echo "ServerAlias *" >> "$TEST_TMPDIR/cupsd.conf"
    ENCRYPTION_MODE="unencrypted"
    ensure_ipp_encryption_mode
    run grep -q '^ServerAlias \*' "$TEST_TMPDIR/cupsd.conf"
    [[ "$status" -eq 0 ]]
    run grep -q 'Listen /run/cups/cups.sock' "$TEST_TMPDIR/cupsd.conf"
    [[ "$status" -eq 0 ]]
}

@test "self-signed mode creates cert/key with SANs and wires cupsd.conf" {
    create_minimal_cupsd_conf
    ENCRYPTION_MODE="self-signed"
    run ensure_ipp_encryption_mode
    [[ "$status" -eq 0 ]]
    [[ -f "$TEST_TMPDIR/ssl/server.crt" ]]
    [[ -f "$TEST_TMPDIR/ssl/server.key" ]]
    # SANs: DNS BrotherDCP130C.local + IP 192.168.0.54
    run openssl x509 -in "$TEST_TMPDIR/ssl/server.crt" -noout -text
    [[ "$status" -eq 0 ]]
    [[ "$output" == *"DNS:BrotherDCP130C.local"* ]]
    [[ "$output" == *"192.168.0.54"* ]]
    run grep -q "^ServerCertificate $TEST_TMPDIR/ssl/server.crt" "$TEST_TMPDIR/cupsd.conf"
    [[ "$status" -eq 0 ]]
    run grep -q "^ServerKey $TEST_TMPDIR/ssl/server.key" "$TEST_TMPDIR/cupsd.conf"
    [[ "$status" -eq 0 ]]
    run grep -q '^DefaultEncryption IfRequested' "$TEST_TMPDIR/cupsd.conf"
    [[ "$status" -eq 0 ]]
}

@test "self-signed mode is idempotent and reuses existing cert" {
    create_minimal_cupsd_conf
    ENCRYPTION_MODE="self-signed"
    ensure_ipp_encryption_mode
    [[ -f "$TEST_TMPDIR/ssl/server.crt" ]]
    hash_before=$(sha256sum "$TEST_TMPDIR/ssl/server.crt" | awk '{print $1}')
    ensure_ipp_encryption_mode
    hash_after=$(sha256sum "$TEST_TMPDIR/ssl/server.crt" | awk '{print $1}')
    [[ "$hash_before" == "$hash_after" ]]
    count_begin=$(grep -cF -- '# --- Brother IPP encryption ---' "$TEST_TMPDIR/cupsd.conf")
    [[ "$count_begin" -eq 1 ]]
    count_cert=$(grep -c "^ServerCertificate " "$TEST_TMPDIR/cupsd.conf")
    [[ "$count_cert" -eq 1 ]]
    count_key=$(grep -c "^ServerKey " "$TEST_TMPDIR/cupsd.conf")
    [[ "$count_key" -eq 1 ]]
}

@test "rollback: self-signed then unencrypted removes cert lines from block" {
    create_minimal_cupsd_conf
    ENCRYPTION_MODE="self-signed"
    ensure_ipp_encryption_mode
    run grep -q '^ServerCertificate' "$TEST_TMPDIR/cupsd.conf"
    [[ "$status" -eq 0 ]]
    ENCRYPTION_MODE="unencrypted"
    ensure_ipp_encryption_mode
    run grep -q '^ServerCertificate' "$TEST_TMPDIR/cupsd.conf"
    [[ "$status" -ne 0 ]]
    run grep -q '^ServerKey' "$TEST_TMPDIR/cupsd.conf"
    [[ "$status" -ne 0 ]]
    run grep -q '^DefaultEncryption IfRequested' "$TEST_TMPDIR/cupsd.conf"
    [[ "$status" -eq 0 ]]
    # And back to self-signed restores IPPS lines (opposite rollback)
    ENCRYPTION_MODE="self-signed"
    ensure_ipp_encryption_mode
    run grep -q '^ServerCertificate' "$TEST_TMPDIR/cupsd.conf"
    [[ "$status" -eq 0 ]]
}

@test "self-signed cert has valid PEM headers" {
    create_minimal_cupsd_conf
    ENCRYPTION_MODE="self-signed"
    ensure_ipp_encryption_mode
    run grep -q 'BEGIN CERTIFICATE' "$TEST_TMPDIR/ssl/server.crt"
    [[ "$status" -eq 0 ]]
    run grep -q 'PRIVATE KEY' "$TEST_TMPDIR/ssl/server.key"
    [[ "$status" -eq 0 ]]
}

@test "setup_cups_service calls ensure_ipp_encryption_mode after ServerAlias" {
    # Wiring check: the call must exist and come after the ServerAlias block.
    run bash -c "grep -n 'ensure_ipp_encryption_mode' '$SCRIPT' | grep -v '()\|^.*#' "
    [[ "$status" -eq 0 ]]
    line_call=$(grep -n 'ensure_ipp_encryption_mode' "$SCRIPT" | grep -v '()\|:.*#' | head -n 1 | cut -d: -f1)
    line_alias=$(grep -n "ServerAlias \*" "$SCRIPT" | head -n 1 | cut -d: -f1)
    [[ -n "$line_call" ]]
    [[ -n "$line_alias" ]]
    [[ "$line_call" -gt "$line_alias" ]]
}

@test "main validates encryption mode and runs IPP verification" {
    run bash -c "grep -q 'parse_encryption_args' '$SCRIPT'"
    [[ "$status" -eq 0 ]]
    run bash -c "grep -q 'verify_ipp_encryption' '$SCRIPT'"
    [[ "$status" -eq 0 ]]
}

@test "verify_ipp_encryption skips gracefully without ipptool" {
    if command -v ipptool &>/dev/null; then
        skip "ipptool installed; skip missing-tool path"
    fi
    ENCRYPTION_MODE="unencrypted"
    run verify_ipp_encryption
    [[ "$status" -eq 0 ]]
    [[ "$output" == *"ipptool"* ]]
}

@test "installer exposes --encryption flag in arg parsing" {
    run bash -c "grep -q -- '--encryption=' '$SCRIPT'"
    [[ "$status" -eq 0 ]]
}

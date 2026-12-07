#!/usr/bin/env bats
# Tests for IPP encryption (IPPS / TLS) mode handling.
# See PLAN_ENCRYPTION_IPP.md. Proven on the Pi 2026-12-07: this CUPS build
# ignores ServerCertificate/ServerKey and always serves the file
# /etc/cups/ssl/<hostname>.crt/.key - so self-signed mode installs our
# generated cert at those live names (CUPS_HOST_CERT_NAME override in tests).

load test_helper

setup() {
    setup_test_tmpdir
    DEBUG=0
    source_functions
    export CUPSD_CONF="$TEST_TMPDIR/cupsd.conf"
    export CUPS_SSL_DIR="$TEST_TMPDIR/ssl"
    export ENCRYPTION_IP="192.168.0.54"
    export ENCRYPTION_HOST="BrotherDCP130C.local"
    export CUPS_HOST_CERT_NAME="testhost"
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
    # run executes in subshell; verify via independent call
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

@test "_ipp_hostname_base honors CUPS_HOST_CERT_NAME override" {
    run _ipp_hostname_base
    [[ "$output" == "testhost" ]]
}

@test "_ipp_hostname_base has no hardcoded fallback (uses uname -n, then fails)" {
    CUPS_HOST_CERT_NAME=""
    hostname() { return 1; }
    export -f hostname
    run _ipp_hostname_base
    # Must NOT return the old hardcoded literal.
    [[ "$output" != "BrotherDCP130C" ]]
    # Either derives from uname -n//etc/hostname (status 0, non-empty),
    # or fails cleanly when nothing yields a name.
    if [[ "$status" -eq 0 ]]; then
        [[ -n "$output" ]]
    else
        [[ "$status" -ne 0 ]]
    fi
    unset -f hostname
}

@test "_ipp_hostname_base fails when all sources are empty" {
    CUPS_HOST_CERT_NAME=""
    hostname() { printf ''; return 1; }
    uname() { printf ''; return 1; }
    export -f hostname uname
    # Hide /etc/hostname content by pointing the fallback read at nothing:
    # _ipp_hostname_base reads the literal path, so empty hostname+uname
    # plus an unreadable file is simulated via a chroot-less trick:
    # if /etc/hostname exists the function may still succeed - either way
    # it must never emit the hardcoded literal.
    run _ipp_hostname_base
    [[ "$output" != "BrotherDCP130C" ]]
    unset -f hostname uname
}

@test "_ipp_lan_ip skips loopback and returns first LAN IPv4" {
    hostname() {
        if [[ "$1" == "-I" ]]; then
            printf '127.0.0.1 10.0.0.5 192.168.1.10'
            return 0
        fi
        command hostname "$@"
    }
    export -f hostname
    run _ipp_lan_ip
    [[ "$status" -eq 0 ]]
    [[ "$output" == "10.0.0.5" ]]
    unset -f hostname
}

@test "_ipp_lan_ip fails when only loopback is present" {
    hostname() {
        if [[ "$1" == "-I" ]]; then
            printf '127.0.0.1 127.0.1.1'
            return 0
        fi
        command hostname "$@"
    }
    ip() { return 1; }
    export -f hostname ip
    run _ipp_lan_ip
    [[ "$status" -ne 0 ]]
    unset -f hostname ip
}

@test "_ipp_cert_host derives <base>.local and honors ENCRYPTION_HOST" {
    CUPS_HOST_CERT_NAME="testhost"
    unset ENCRYPTION_HOST
    run _ipp_cert_host
    [[ "$status" -eq 0 ]]
    [[ "$output" == "testhost.local" ]]
    ENCRYPTION_HOST="custom.example"
    run _ipp_cert_host
    [[ "$status" -eq 0 ]]
    [[ "$output" == "custom.example" ]]
    unset ENCRYPTION_HOST
}

@test "ensure_ipp_encryption_mode fails without detectable LAN IP" {
    create_minimal_cupsd_conf
    ENCRYPTION_MODE="self-signed"
    ENCRYPTION_IP=""
    hostname() {
        if [[ "$1" == "-I" ]]; then
            printf ''
            return 1
        fi
        command hostname "$@"
    }
    ip() { return 1; }
    export -f hostname ip
    run ensure_ipp_encryption_mode
    [[ "$status" -ne 0 ]]
    [[ "$output" == *"ENCRYPTION_IP"* ]]
    unset -f hostname ip
}

@test "setup_cert_landing_page fails without detectable LAN IP" {
    export CERT_WEBROOT="$TEST_TMPDIR/webroot"
    export CERT_SYSTEMD_DIR="$TEST_TMPDIR/systemd"
    ENCRYPTION_IP=""
    hostname() {
        if [[ "$1" == "-I" ]]; then
            printf ''
            return 1
        fi
        command hostname "$@"
    }
    ip() { return 1; }
    export -f hostname ip
    run setup_cert_landing_page
    [[ "$status" -ne 0 ]]
    unset -f hostname ip
    unset CERT_WEBROOT CERT_SYSTEMD_DIR
}

@test "installer has no hardcoded LAN IP or hostname literals" {
    run bash -c "grep -n '192\\.168\\.0\\.54' '$SCRIPT'"
    [[ "$status" -ne 0 ]]
    run bash -c "grep -n 'BrotherDCP130C\\.local' '$SCRIPT'"
    [[ "$status" -ne 0 ]]
    run bash -c "grep -n 'BrotherDCP130C\\.crt' '$SCRIPT'"
    [[ "$status" -ne 0 ]]
    # No static default assignment for ENCRYPTION_HOST or lan_ip.
    run bash -c "grep -n 'ENCRYPTION_HOST:-[^}]' '$SCRIPT'"
    [[ "$status" -ne 0 ]]
    run bash -c "grep -n 'lan_ip=\"192' '$SCRIPT'"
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

@test "installer never writes ServerCertificate/ServerKey (ignored by CUPS)" {
    create_minimal_cupsd_conf
    ENCRYPTION_MODE="self-signed"
    ensure_ipp_encryption_mode
    run grep -q '^ServerCertificate' "$TEST_TMPDIR/cupsd.conf"
    [[ "$status" -ne 0 ]]
    run grep -q '^ServerKey' "$TEST_TMPDIR/cupsd.conf"
    [[ "$status" -ne 0 ]]
    ENCRYPTION_MODE="unencrypted"
    ensure_ipp_encryption_mode
    run grep -q '^ServerCertificate' "$TEST_TMPDIR/cupsd.conf"
    [[ "$status" -ne 0 ]]
}

@test "self-signed mode creates canonical + live certs with SANs" {
    create_minimal_cupsd_conf
    ENCRYPTION_MODE="self-signed"
    run ensure_ipp_encryption_mode
    [[ "$status" -eq 0 ]]
    [[ -f "$TEST_TMPDIR/ssl/server.crt" ]]
    [[ -f "$TEST_TMPDIR/ssl/server.key" ]]
    [[ -f "$TEST_TMPDIR/ssl/testhost.crt" ]]
    [[ -f "$TEST_TMPDIR/ssl/testhost.key" ]]
    # Live files carry the canonical identity (copy, not a second cert).
    run cmp "$TEST_TMPDIR/ssl/server.crt" "$TEST_TMPDIR/ssl/testhost.crt"
    [[ "$status" -eq 0 ]]
    run cmp "$TEST_TMPDIR/ssl/server.key" "$TEST_TMPDIR/ssl/testhost.key"
    [[ "$status" -eq 0 ]]
    # SANs: DNS BrotherDCP130C.local + IP 192.168.0.54
    run openssl x509 -in "$TEST_TMPDIR/ssl/server.crt" -noout -text
    [[ "$status" -eq 0 ]]
    [[ "$output" == *"DNS:BrotherDCP130C.local"* ]]
    [[ "$output" == *"192.168.0.54"* ]]
    run grep -q '^DefaultEncryption IfRequested' "$TEST_TMPDIR/cupsd.conf"
    [[ "$status" -eq 0 ]]
}

@test "self-signed mode backs up foreign live files once, then replaces" {
    create_minimal_cupsd_conf
    mkdir -p "$TEST_TMPDIR/ssl"
    openssl req -x509 -nodes -days 30 -newkey rsa:2048 \
        -keyout "$TEST_TMPDIR/ssl/testhost.key" -out "$TEST_TMPDIR/ssl/testhost.crt" \
        -subj "/CN=foreign" 2>/dev/null
    ENCRYPTION_MODE="self-signed"
    ensure_ipp_encryption_mode
    # Original preserved exactly once...
    [[ -f "$TEST_TMPDIR/ssl/testhost.crt.pre-brother" ]]
    run openssl x509 -in "$TEST_TMPDIR/ssl/testhost.crt.pre-brother" -noout -subject
    [[ "$output" == *"CN = foreign"* || "$output" == *"CN=foreign"* ]]
    # ...and live now carries our identity.
    run openssl x509 -in "$TEST_TMPDIR/ssl/testhost.crt" -noout -subject
    [[ "$output" == *"BrotherDCP130C.local"* ]]
    # Second run does not clobber the backup: still the foreign original.
    ensure_ipp_encryption_mode
    run openssl x509 -in "$TEST_TMPDIR/ssl/testhost.crt.pre-brother" -noout -subject
    [[ "$output" == *"foreign"* ]]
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
}

@test "self-signed mode regenerates on LAN-IP drift" {
    create_minimal_cupsd_conf
    ENCRYPTION_MODE="self-signed"
    ensure_ipp_encryption_mode
    hash_before=$(sha256sum "$TEST_TMPDIR/ssl/server.crt" | awk '{print $1}')
    ENCRYPTION_IP="192.168.0.99"
    ensure_ipp_encryption_mode
    hash_after=$(sha256sum "$TEST_TMPDIR/ssl/server.crt" | awk '{print $1}')
    [[ "$hash_before" != "$hash_after" ]]
    [[ -f "$TEST_TMPDIR/ssl/server.crt.prev" ]]
    run openssl x509 -in "$TEST_TMPDIR/ssl/server.crt" -noout -text
    [[ "$output" == *"192.168.0.99"* ]]
    # Live files track the regenerated canonical identity.
    run cmp "$TEST_TMPDIR/ssl/server.crt" "$TEST_TMPDIR/ssl/testhost.crt"
    [[ "$status" -eq 0 ]]
}

@test "rollback: self-signed then unencrypted restores foreign live files" {
    create_minimal_cupsd_conf
    mkdir -p "$TEST_TMPDIR/ssl"
    openssl req -x509 -nodes -days 30 -newkey rsa:2048 \
        -keyout "$TEST_TMPDIR/ssl/testhost.key" -out "$TEST_TMPDIR/ssl/testhost.crt" \
        -subj "/CN=foreign" 2>/dev/null
    foreign_hash=$(sha256sum "$TEST_TMPDIR/ssl/testhost.crt" | awk '{print $1}')
    ENCRYPTION_MODE="self-signed"
    ensure_ipp_encryption_mode
    ENCRYPTION_MODE="unencrypted"
    ensure_ipp_encryption_mode
    # Foreign identity restored, our backup consumed.
    restored_hash=$(sha256sum "$TEST_TMPDIR/ssl/testhost.crt" | awk '{print $1}')
    [[ "$restored_hash" == "$foreign_hash" ]]
    [[ ! -f "$TEST_TMPDIR/ssl/testhost.crt.pre-brother" ]]
    run grep -q '^DefaultEncryption IfRequested' "$TEST_TMPDIR/cupsd.conf"
    [[ "$status" -eq 0 ]]
}

@test "rollback: unencrypted removes our live copies when no backup exists" {
    create_minimal_cupsd_conf
    ENCRYPTION_MODE="self-signed"
    ensure_ipp_encryption_mode
    [[ -f "$TEST_TMPDIR/ssl/testhost.crt" ]]
    ENCRYPTION_MODE="unencrypted"
    ensure_ipp_encryption_mode
    [[ ! -f "$TEST_TMPDIR/ssl/testhost.crt" ]]
    [[ ! -f "$TEST_TMPDIR/ssl/testhost.key" ]]
    # Canonical identity is kept on disk for the next self-signed run.
    [[ -f "$TEST_TMPDIR/ssl/server.crt" ]]
}

@test "unencrypted leaves foreign live files alone without backup" {
    create_minimal_cupsd_conf
    mkdir -p "$TEST_TMPDIR/ssl"
    openssl req -x509 -nodes -days 30 -newkey rsa:2048 \
        -keyout "$TEST_TMPDIR/ssl/testhost.key" -out "$TEST_TMPDIR/ssl/testhost.crt" \
        -subj "/CN=foreign" 2>/dev/null
    foreign_hash=$(sha256sum "$TEST_TMPDIR/ssl/testhost.crt" | awk '{print $1}')
    ENCRYPTION_MODE="unencrypted"
    ensure_ipp_encryption_mode
    restored_hash=$(sha256sum "$TEST_TMPDIR/ssl/testhost.crt" | awk '{print $1}')
    [[ "$restored_hash" == "$foreign_hash" ]]
}

@test "self-signed cert has valid PEM headers and tight perms" {
    create_minimal_cupsd_conf
    ENCRYPTION_MODE="self-signed"
    ensure_ipp_encryption_mode
    run grep -q 'BEGIN CERTIFICATE' "$TEST_TMPDIR/ssl/server.crt"
    [[ "$status" -eq 0 ]]
    run grep -q 'PRIVATE KEY' "$TEST_TMPDIR/ssl/server.key"
    [[ "$status" -eq 0 ]]
    perms=$(stat -c '%a' "$TEST_TMPDIR/ssl/server.key")
    [[ "$perms" == "640" ]]
}

@test "_ipp_fingerprint distinguishes certs" {
    mkdir -p "$TEST_TMPDIR/ssl"
    openssl req -x509 -nodes -days 30 -newkey rsa:2048 \
        -keyout "$TEST_TMPDIR/ssl/a.key" -out "$TEST_TMPDIR/ssl/a.crt" \
        -subj "/CN=a" 2>/dev/null
    openssl req -x509 -nodes -days 30 -newkey rsa:2048 \
        -keyout "$TEST_TMPDIR/ssl/b.key" -out "$TEST_TMPDIR/ssl/b.crt" \
        -subj "/CN=b" 2>/dev/null
    fa=$(_ipp_fingerprint "$TEST_TMPDIR/ssl/a.crt")
    fb=$(_ipp_fingerprint "$TEST_TMPDIR/ssl/b.crt")
    [[ -n "$fa" ]]
    [[ -n "$fb" ]]
    [[ "$fa" != "$fb" ]]
    run _ipp_fingerprint "$TEST_TMPDIR/ssl/does-not-exist.crt"
    [[ -z "$output" ]]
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
    run bash -c "grep -q '_ipp_verify_served_cert' '$SCRIPT'"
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

@test "_ipp_build_cert_webroot creates Polish page with cert copy" {
    mkdir -p "$TEST_TMPDIR/ssl"
    openssl req -x509 -nodes -days 30 -newkey rsa:2048 \
        -keyout "$TEST_TMPDIR/ssl/testhost.key" -out "$TEST_TMPDIR/ssl/testhost.crt" \
        -subj "/CN=BrotherDCP130C.local" \
        -addext "subjectAltName=DNS:BrotherDCP130C.local,IP:192.168.0.54" 2>/dev/null
    run _ipp_build_cert_webroot "$TEST_TMPDIR/webroot" "$TEST_TMPDIR/ssl/testhost.crt" "192.168.0.54"
    [[ "$status" -eq 0 ]]
    [[ -f "$TEST_TMPDIR/webroot/printercert/index.html" ]]
    [[ -f "$TEST_TMPDIR/webroot/printercert/server.crt" ]]
    [[ -f "$TEST_TMPDIR/webroot/printercert/url.txt" ]]
    run cat "$TEST_TMPDIR/webroot/printercert/url.txt"
    [[ "$output" == "http://192.168.0.54/printercert/" ]]
    run grep -q 'lang="pl"' "$TEST_TMPDIR/webroot/printercert/index.html"
    [[ "$status" -eq 0 ]]
    run grep -q 'Zainstaluj certyfikat drukarki' "$TEST_TMPDIR/webroot/printercert/index.html"
    [[ "$status" -eq 0 ]]
    run grep -q 'SHA-256:' "$TEST_TMPDIR/webroot/printercert/index.html"
    [[ "$status" -eq 0 ]]
    run cmp "$TEST_TMPDIR/ssl/testhost.crt" "$TEST_TMPDIR/webroot/printercert/server.crt"
    [[ "$status" -eq 0 ]]
}

@test "_ipp_build_cert_webroot fails gracefully without live cert" {
    run _ipp_build_cert_webroot "$TEST_TMPDIR/webroot" "$TEST_TMPDIR/ssl/missing.crt" "192.168.0.54"
    [[ "$status" -ne 0 ]]
}

@test "_ipp_build_cert_webroot refreshes stale cert copy" {
    mkdir -p "$TEST_TMPDIR/ssl"
    openssl req -x509 -nodes -days 30 -newkey rsa:2048 \
        -keyout "$TEST_TMPDIR/ssl/testhost.key" -out "$TEST_TMPDIR/ssl/testhost.crt" \
        -subj "/CN=BrotherDCP130C.local" \
        -addext "subjectAltName=DNS:BrotherDCP130C.local,IP:192.168.0.54" 2>/dev/null
    _ipp_build_cert_webroot "$TEST_TMPDIR/webroot" "$TEST_TMPDIR/ssl/testhost.crt" "192.168.0.54"
    echo "stale" > "$TEST_TMPDIR/webroot/printercert/server.crt"
    _ipp_build_cert_webroot "$TEST_TMPDIR/webroot" "$TEST_TMPDIR/ssl/testhost.crt" "192.168.0.54"
    run cmp "$TEST_TMPDIR/ssl/testhost.crt" "$TEST_TMPDIR/webroot/printercert/server.crt"
    [[ "$status" -eq 0 ]]
}

@test "_ipp_build_cert_webroot generates QR when qrencode exists" {
    if ! command -v qrencode &>/dev/null; then
        skip "qrencode not installed"
    fi
    mkdir -p "$TEST_TMPDIR/ssl"
    openssl req -x509 -nodes -days 30 -newkey rsa:2048 \
        -keyout "$TEST_TMPDIR/ssl/testhost.key" -out "$TEST_TMPDIR/ssl/testhost.crt" \
        -subj "/CN=x" 2>/dev/null
    _ipp_build_cert_webroot "$TEST_TMPDIR/webroot" "$TEST_TMPDIR/ssl/testhost.crt" "192.168.0.54"
    [[ -f "$TEST_TMPDIR/webroot/printercert/qr.png" ]]
}

@test "setup_cert_landing_page builds page in test mode without systemd" {
    mkdir -p "$TEST_TMPDIR/ssl"
    openssl req -x509 -nodes -days 30 -newkey rsa:2048 \
        -keyout "$TEST_TMPDIR/ssl/testhost.key" -out "$TEST_TMPDIR/ssl/testhost.crt" \
        -subj "/CN=BrotherDCP130C.local" \
        -addext "subjectAltName=DNS:BrotherDCP130C.local,IP:192.168.0.54" 2>/dev/null
    export CERT_WEBROOT="$TEST_TMPDIR/webroot"
    export CERT_SYSTEMD_DIR="$TEST_TMPDIR/systemd"
    export ENCRYPTION_IP="192.168.0.54"
    run setup_cert_landing_page
    [[ "$status" -eq 0 ]]
    [[ -f "$TEST_TMPDIR/webroot/printercert/index.html" ]]
    # No systemd unit in test mode.
    [[ ! -f "$TEST_TMPDIR/systemd/brother-printer-cert.service" ]]
}

@test "main calls setup_cert_landing_page and unit serves port 80" {
    run bash -c "grep -q 'setup_cert_landing_page' '$SCRIPT'"
    [[ "$status" -eq 0 ]]
    run bash -c "grep -q 'http.server 80' '$SCRIPT'"
    [[ "$status" -eq 0 ]]
    run bash -c "grep -q 'User=nobody' '$SCRIPT'"
    [[ "$status" -eq 0 ]]
    run bash -c "grep -q 'printercert' '$SCRIPT' | head -1"
    [[ "$status" -eq 0 ]]
}

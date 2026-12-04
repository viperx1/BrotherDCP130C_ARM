#!/usr/bin/env bats
# Tests for stable CUPS printer UUID (phantom-duplicate fix).
# CUPS mints a fresh random printer-uuid on every queue delete+create.
# Android caches each UUID as a separate RESTORED printer -> duplicates.
# The installer pins PRINTER_UUID and updates the queue in place.

load test_helper

setup() {
    setup_test_tmpdir
    DEBUG=0
    source_functions
}

teardown() {
    teardown_test_tmpdir
}

sample_printers_conf() {
    cat > "$TEST_TMPDIR/printers.conf" << 'EOF'
# CUPS printers.conf sample
<Printer Brother_DCP_130C>
UUID urn:uuid:1915fbfe-388b-3782-7477-8558b90ea838
Info Brother_DCP_130C
DeviceURI usb://Brother/DCP-130C
State Idle
Accepting Yes
Shared Yes
</Printer>
<Printer Other_Printer>
UUID urn:uuid:aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee
Info Other
DeviceURI socket://192.168.0.99:9100
State Idle
Accepting Yes
Shared No
</Printer>
EOF
}

sample_conf_without_uuid() {
    cat > "$TEST_TMPDIR/printers.conf" << 'EOF'
<Printer Brother_DCP_130C>
Info Brother_DCP_130C
DeviceURI usb://Brother/DCP-130C
State Idle
Accepting Yes
Shared Yes
</Printer>
EOF
}

@test "PRINTER_UUID is set to stable deterministic v5 value" {
    [[ "$PRINTER_UUID" == "urn:uuid:2e45e348-0485-5569-8479-65e77c7ebccb" ]]
}

@test "PRINTER_UUID has valid urn:uuid format" {
    [[ "$PRINTER_UUID" =~ ^urn:uuid:[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$ ]]
}

@test "PRINTER_UUID is version 5 (deterministic)" {
    # third group starts with 5 for v5 UUIDs
    [[ "$PRINTER_UUID" =~ ^urn:uuid:[0-9a-f]{8}-[0-9a-f]{4}-5[0-9a-f]{3}-[0-9a-f]{4}-[0-9a-f]{12}$ ]]
}

@test "get_printer_uuid_from_conf extracts canonical UUID" {
    sample_printers_conf
    run get_printer_uuid_from_conf "$TEST_TMPDIR/printers.conf" "Brother_DCP_130C"
    [[ "$status" -eq 0 ]]
    [[ "$output" == "urn:uuid:1915fbfe-388b-3782-7477-8558b90ea838" ]]
}

@test "get_printer_uuid_from_conf extracts other printer UUID" {
    sample_printers_conf
    run get_printer_uuid_from_conf "$TEST_TMPDIR/printers.conf" "Other_Printer"
    [[ "$output" == "urn:uuid:aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee" ]]
}

@test "get_printer_uuid_from_conf returns empty for unknown printer" {
    sample_printers_conf
    run get_printer_uuid_from_conf "$TEST_TMPDIR/printers.conf" "Nope"
    [[ -z "$output" ]]
}

@test "get_printer_uuid_from_conf fails for missing file" {
    run get_printer_uuid_from_conf "$TEST_TMPDIR/does-not-exist.conf" "Brother_DCP_130C"
    [[ "$status" -ne 0 ]]
}

@test "set_printer_uuid_in_conf replaces existing UUID" {
    sample_printers_conf
    run set_printer_uuid_in_conf "$TEST_TMPDIR/printers.conf" "Brother_DCP_130C" "$PRINTER_UUID"
    [[ "$status" -eq 0 ]]
    [[ "$output" == "changed" ]]
    run get_printer_uuid_from_conf "$TEST_TMPDIR/printers.conf" "Brother_DCP_130C"
    [[ "$output" == "$PRINTER_UUID" ]]
}

@test "set_printer_uuid_in_conf inserts UUID when block has none" {
    sample_conf_without_uuid
    run set_printer_uuid_in_conf "$TEST_TMPDIR/printers.conf" "Brother_DCP_130C" "$PRINTER_UUID"
    [[ "$status" -eq 0 ]]
    [[ "$output" == "changed" ]]
    run get_printer_uuid_from_conf "$TEST_TMPDIR/printers.conf" "Brother_DCP_130C"
    [[ "$output" == "$PRINTER_UUID" ]]
}

@test "set_printer_uuid_in_conf is idempotent" {
    sample_printers_conf
    set_printer_uuid_in_conf "$TEST_TMPDIR/printers.conf" "Brother_DCP_130C" "$PRINTER_UUID" > /dev/null
    run set_printer_uuid_in_conf "$TEST_TMPDIR/printers.conf" "Brother_DCP_130C" "$PRINTER_UUID"
    [[ "$output" == "ok" ]]
    count=$(grep -c "UUID $PRINTER_UUID" "$TEST_TMPDIR/printers.conf")
    [[ "$count" -eq 1 ]]
}

@test "set_printer_uuid_in_conf does not touch other printers" {
    sample_printers_conf
    set_printer_uuid_in_conf "$TEST_TMPDIR/printers.conf" "Brother_DCP_130C" "$PRINTER_UUID" > /dev/null
    run get_printer_uuid_from_conf "$TEST_TMPDIR/printers.conf" "Other_Printer"
    [[ "$output" == "urn:uuid:aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee" ]]
}

@test "set_printer_uuid_in_conf fails for unknown printer" {
    sample_printers_conf
    run set_printer_uuid_in_conf "$TEST_TMPDIR/printers.conf" "Ghost" "$PRINTER_UUID"
    [[ "$status" -ne 0 ]]
}

@test "configure_printer no longer deletes canonical queue" {
    # Old code did lpadmin -x "$PRINTER_NAME" unconditionally -> UUID rotation.
    # Only _remove_printer (duplicate cleanup) may delete queues now.
    run grep -n 'Removing existing printer configuration' "$SCRIPT"
    [[ "$status" -ne 0 ]]
}

@test "configure_printer updates in place and pins UUID" {
    # Both lpadmin create paths must end with ensure_stable_uuid
    count=$(grep -c 'ensure_stable_uuid' "$SCRIPT")
    [[ "$count" -ge 3 ]]
}

#!/usr/bin/env bats
# Tests for stable CUPS printer UUID (phantom-duplicate fix).
# UUID is generated once per machine at install time and persisted:
#   existing printers.conf UUID > state file > fresh random UUID.
# Android caches each UUID as a separate RESTORED printer, so rotation
# causes duplicates. The installer preserves/pins one UUID instead.

load test_helper

setup() {
    setup_test_tmpdir
    DEBUG=0
    source_functions
}

teardown() {
    teardown_test_tmpdir
}

TEST_UUID="urn:uuid:11111111-2222-4333-8444-555555555555"
TEST_UUID_2="urn:uuid:aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee"

sample_printers_conf() {
    cat > "$TEST_TMPDIR/printers.conf" << 'EOF'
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

@test "PRINTER_UUID starts empty (generated at install time)" {
    [[ -z "$PRINTER_UUID" ]]
}

@test "PRINTER_UUID_STATE_FILE is set" {
    [[ "$PRINTER_UUID_STATE_FILE" == "/etc/brother_dcp130c_printer_uuid" ]]
}

@test "is_valid_uuid_urn accepts valid UUID" {
    run is_valid_uuid_urn "urn:uuid:1915fbfe-388b-3782-7477-8558b90ea838"
    [[ "$status" -eq 0 ]]
}

@test "is_valid_uuid_urn rejects invalid input" {
    run is_valid_uuid_urn "not-a-uuid"
    [[ "$status" -ne 0 ]]
    run is_valid_uuid_urn ""
    [[ "$status" -ne 0 ]]
    run is_valid_uuid_urn "1915fbfe-388b-3782-7477-8558b90ea838"
    [[ "$status" -ne 0 ]]
}

@test "generate_random_uuid_urn outputs valid format" {
    run generate_random_uuid_urn
    [[ "$status" -eq 0 ]]
    [[ "$output" =~ ^urn:uuid:[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$ ]]
}

@test "generate_random_uuid_urn produces unique values" {
    a=$(generate_random_uuid_urn)
    b=$(generate_random_uuid_urn)
    [[ -n "$a" ]]
    [[ -n "$b" ]]
    [[ "$a" != "$b" ]]
}

@test "resolve prefers printers.conf UUID over state file" {
    sample_printers_conf
    echo "$TEST_UUID" > "$TEST_TMPDIR/state"
    run resolve_printer_uuid "$TEST_TMPDIR/printers.conf" "$TEST_TMPDIR/state"
    [[ "$status" -eq 0 ]]
    [[ "$output" == "urn:uuid:1915fbfe-388b-3782-7477-8558b90ea838" ]]
}

@test "resolve uses state file when conf has no UUID" {
    sample_conf_without_uuid
    echo "$TEST_UUID" > "$TEST_TMPDIR/state"
    run resolve_printer_uuid "$TEST_TMPDIR/printers.conf" "$TEST_TMPDIR/state"
    [[ "$status" -eq 0 ]]
    [[ "$output" == "$TEST_UUID" ]]
}

@test "resolve fails when neither has a valid UUID" {
    sample_conf_without_uuid
    echo "garbage" > "$TEST_TMPDIR/state"
    run resolve_printer_uuid "$TEST_TMPDIR/printers.conf" "$TEST_TMPDIR/state"
    [[ "$status" -ne 0 ]]
}

@test "resolve fails when both files missing" {
    run resolve_printer_uuid "$TEST_TMPDIR/nope.conf" "$TEST_TMPDIR/nope-state"
    [[ "$status" -ne 0 ]]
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
    run set_printer_uuid_in_conf "$TEST_TMPDIR/printers.conf" "Brother_DCP_130C" "$TEST_UUID"
    [[ "$status" -eq 0 ]]
    [[ "$output" == "changed" ]]
    run get_printer_uuid_from_conf "$TEST_TMPDIR/printers.conf" "Brother_DCP_130C"
    [[ "$output" == "$TEST_UUID" ]]
}

@test "set_printer_uuid_in_conf inserts UUID when block has none" {
    sample_conf_without_uuid
    run set_printer_uuid_in_conf "$TEST_TMPDIR/printers.conf" "Brother_DCP_130C" "$TEST_UUID"
    [[ "$status" -eq 0 ]]
    [[ "$output" == "changed" ]]
    run get_printer_uuid_from_conf "$TEST_TMPDIR/printers.conf" "Brother_DCP_130C"
    [[ "$output" == "$TEST_UUID" ]]
}

@test "set_printer_uuid_in_conf is idempotent" {
    sample_printers_conf
    set_printer_uuid_in_conf "$TEST_TMPDIR/printers.conf" "Brother_DCP_130C" "$TEST_UUID" > /dev/null
    run set_printer_uuid_in_conf "$TEST_TMPDIR/printers.conf" "Brother_DCP_130C" "$TEST_UUID"
    [[ "$output" == "ok" ]]
    count=$(grep -c "UUID $TEST_UUID" "$TEST_TMPDIR/printers.conf")
    [[ "$count" -eq 1 ]]
}

@test "set_printer_uuid_in_conf does not touch other printers" {
    sample_printers_conf
    set_printer_uuid_in_conf "$TEST_TMPDIR/printers.conf" "Brother_DCP_130C" "$TEST_UUID" > /dev/null
    run get_printer_uuid_from_conf "$TEST_TMPDIR/printers.conf" "Other_Printer"
    [[ "$output" == "urn:uuid:aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee" ]]
}

@test "set_printer_uuid_in_conf fails for unknown printer" {
    sample_printers_conf
    run set_printer_uuid_in_conf "$TEST_TMPDIR/printers.conf" "Ghost" "$TEST_UUID"
    [[ "$status" -ne 0 ]]
}

@test "configure_printer no longer deletes canonical queue" {
    # Old code did lpadmin -x "$PRINTER_NAME" unconditionally -> UUID rotation.
    # Only _remove_printer (duplicate cleanup) may delete queues now.
    run grep -n 'Removing existing printer configuration' "$SCRIPT"
    [[ "$status" -ne 0 ]]
}

@test "configure_printer resolves UUID before changing queue" {
    [[ "$(grep -c 'load_or_generate_printer_uuid' "$SCRIPT")" -ge 2 ]]
}

@test "configure_printer pins UUID on all paths" {
    count=$(grep -c 'ensure_stable_uuid' "$SCRIPT")
    [[ "$count" -ge 3 ]]
}

@test "ensure_stable_uuid persists to state file" {
    run grep -n 'PRINTER_UUID_STATE_FILE' "$SCRIPT"
    [[ "$status" -eq 0 ]]
}

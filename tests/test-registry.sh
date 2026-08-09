#!/usr/bin/env bash
set -euo pipefail

TEST_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/test-common.sh
source "$TEST_DIR/lib/test-common.sh"

test_init
test_case registry

export YUBIKIT_REGISTRY="$TEST_CASE_DIR/registry/key-registry.tsv"
registry_lib="$REPO_ROOT/lib/registry.sh"

registry_call() {
    bash -c 'set -euo pipefail; source "$1"; shift; "$@"' _ "$registry_lib" "$@"
}

run_capture registry_call yubikit_registry_init
assert_success "registry initialization should succeed"
assert_file_content $'serial\tlabel\tkeyfile\tpubfile\ttype\tcomment' "$YUBIKIT_REGISTRY"
assert_mode 600 "$YUBIKIT_REGISTRY"

keyfile='/tmp/key path\tname'
pubfile='/tmp/key path\nname.pub'
comment='comment with spaces and literal\ntext'
run_capture registry_call yubikit_registry_insert \
    1001 'label one' "$keyfile" "$pubfile" ed25519-sk "$comment"
assert_success "insert should succeed"

expected_row=$(printf '%s\t%s\t%s\t%s\t%s\t%s' \
    1001 'label one' "$keyfile" "$pubfile" ed25519-sk "$comment")
actual_row=$(sed -n '2p' "$YUBIKIT_REGISTRY")
assert_eq "$expected_row" "$actual_row" "insert should preserve spaces and literal backslashes"

run_capture registry_call yubikit_registry_find_by_serial 1001
assert_success
assert_eq "$expected_row" "$TEST_STDOUT" "find-by-serial should return the row"

run_capture registry_call yubikit_registry_find_by_label 'label one'
assert_success
assert_eq "$expected_row" "$TEST_STDOUT" "find-by-label should return the row"

run_capture registry_call yubikit_registry_print_rows
assert_success
assert_eq "$expected_row" "$TEST_STDOUT" "print rows should omit the header"

before_collision=$(file_digest "$YUBIKIT_REGISTRY")
run_capture registry_call yubikit_registry_insert \
    1001 different /tmp/different /tmp/different.pub ed25519-sk ''
assert_failure "duplicate serial should fail"
assert_contains "$TEST_STDERR" 'serial already registered'
assert_eq "$before_collision" "$(file_digest "$YUBIKIT_REGISTRY")" "serial collision must not rewrite registry"

run_capture registry_call yubikit_registry_insert \
    2002 'label one' /tmp/different /tmp/different.pub ed25519-sk ''
assert_failure "duplicate label should fail"
assert_contains "$TEST_STDERR" 'label already exists'
assert_eq "$before_collision" "$(file_digest "$YUBIKIT_REGISTRY")" "label collision must not rewrite registry"

run_capture registry_call yubikit_registry_insert \
    3003 tabbed $'/tmp/bad\tpath' /tmp/bad.pub ed25519-sk ''
assert_failure "tab should be rejected"
assert_contains "$TEST_STDERR" 'contains a tab or newline'

run_capture registry_call yubikit_registry_insert \
    3003 newline /tmp/bad /tmp/bad.pub ed25519-sk $'bad\ncomment'
assert_failure "newline should be rejected"
assert_contains "$TEST_STDERR" 'contains a tab or newline'
assert_eq "$before_collision" "$(file_digest "$YUBIKIT_REGISTRY")" "invalid fields must not mutate registry"
assert_no_files_matching "$(dirname "$YUBIKIT_REGISTRY")" 'key-registry.tsv.tmp.*'

malformed_registry="$TEST_CASE_DIR/malformed.tsv"
printf 'wrong\theader\n' > "$malformed_registry"
export YUBIKIT_REGISTRY="$malformed_registry"
run_capture registry_call yubikit_registry_require
assert_failure "malformed header should fail"
assert_contains "$TEST_STDERR" 'invalid registry header'

legacy_registry="$TEST_CASE_DIR/legacy.tsv"
export YUBIKIT_REGISTRY="$legacy_registry"
run_capture registry_call yubikit_registry_upsert \
    4004 legacy /tmp/legacy /tmp/legacy.pub ed25519-sk first
assert_success "legacy upsert should insert"
run_capture registry_call yubikit_registry_upsert \
    4004 replacement /tmp/replacement /tmp/replacement.pub ed25519-sk second
assert_success "legacy upsert should replace matching serial"
legacy_rows=$(tail -n +2 "$legacy_registry")
assert_eq $'4004\treplacement\t/tmp/replacement\t/tmp/replacement.pub\ted25519-sk\tsecond' \
    "$legacy_rows" "legacy upsert replacement behavior should remain characterized"
assert_mode 600 "$legacy_registry"

test_done

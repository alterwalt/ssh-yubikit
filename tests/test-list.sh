#!/usr/bin/env bash
set -euo pipefail

TEST_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/test-common.sh
source "$TEST_DIR/lib/test-common.sh"

test_init

setup_list_case() {
    local name="${1:?missing case name}"

    test_case "$name"
    PROJECT="$(copy_runtime_project)"
    LIST="$PROJECT/bin/yk-list"
    REGISTRY="$TEST_CASE_DIR/key-registry.tsv"
    DETECT_LOG="$TEST_CASE_DIR/yk-detect.log"

    export LIST_DETECTED_SERIALS=""
    export LIST_DETECT_STATUS=0
    export LIST_DETECT_LOG="$DETECT_LOG"
    export YUBIKIT_REGISTRY="$REGISTRY"

    write_project_mock "$PROJECT" bin/yk-detect <<'EOF'
printf 'argc=%s' "$#" > "$LIST_DETECT_LOG"
for argument in "$@"; do
    printf ' arg=%s' "$argument" >> "$LIST_DETECT_LOG"
done
printf '\n' >> "$LIST_DETECT_LOG"

if [[ "$LIST_DETECT_STATUS" -ne 0 ]]; then
    exit "$LIST_DETECT_STATUS"
fi

if [[ -n "$LIST_DETECTED_SERIALS" ]]; then
    printf '%s\n' "$LIST_DETECTED_SERIALS"
fi
EOF

    MINIMAL_PATH="$TEST_CASE_DIR/minimal-bin"
    mkdir -p "$MINIMAL_PATH"
    ln -s "$(command -v bash)" "$MINIMAL_PATH/bash"
    ln -s "$(command -v dirname)" "$MINIMAL_PATH/dirname"
    ln -s "$(command -v grep)" "$MINIMAL_PATH/grep"
}

write_registry() {
    printf 'serial\tlabel\tkeyfile\tpubfile\ttype\tcomment\n' > "$REGISTRY"
    while [[ "$#" -gt 0 ]]; do
        printf '%s\n' "$1" >> "$REGISTRY"
        shift
    done
    chmod 600 "$REGISTRY"
}

expected_list_row() {
    printf '%-14s %-24s %-8s %-8s %-9s %s' "$@"
}

setup_list_case matching-device
matching_key="$HOME/.ssh/matching key"
matching_pub="${matching_key}.pub"
printf 'stub\n' > "$matching_key"
printf 'sk-ssh-ed25519@openssh.com BLOB matching\n' > "$matching_pub"
write_registry "$(printf '%s\t%s\t%s\t%s\t%s\t%s' \
    1001 matching "$matching_key" "$matching_pub" ed25519-sk primary)"
export LIST_DETECTED_SERIALS=1001
run_capture env PATH="$MINIMAL_PATH" "$LIST"
assert_status 0 "matching detected serial should list successfully"
assert_contains "$TEST_STDOUT" "$(expected_list_row 1001 matching yes yes yes "$matching_key")" \
    "matching registered identity should be present"
assert_file_content 'argc=1 arg=--quiet' "$DETECT_LOG" "yk-list should invoke yk-detect quietly"
assert_contains "$TEST_STDOUT" "SERIAL" "table should retain serial heading"
assert_contains "$TEST_STDOUT" "LABEL" "table should retain label heading"
assert_contains "$TEST_STDOUT" "KEYFILE" "table should retain keyfile heading"
assert_contains "$TEST_STDOUT" "PUBFILE" "table should retain pubfile heading"
assert_contains "$TEST_STDOUT" "PRESENT" "table should retain presence heading"

setup_list_case no-device
keyfile="$HOME/.ssh/not-present"
pubfile="${keyfile}.pub"
printf 'stub\n' > "$keyfile"
printf 'sk-ssh-ed25519@openssh.com BLOB absent\n' > "$pubfile"
write_registry "$(printf '%s\t%s\t%s\t%s\t%s\t%s' \
    1001 absent "$keyfile" "$pubfile" ed25519-sk '')"
export LIST_DETECT_STATUS=1
run_capture env PATH="$MINIMAL_PATH" "$LIST"
assert_status 0 "normal no-device discovery should still list registry rows"
assert_contains "$TEST_STDOUT" "$(expected_list_row 1001 absent yes yes no "$keyfile")" \
    "no-device result should report registered identity as not present"
assert_eq "" "$TEST_STDERR" "normal no-device listing should not emit a discovery error"

setup_list_case multiple-rows
first_key="$HOME/.ssh/first"
first_pub="${first_key}.pub"
second_key="$HOME/.ssh/second"
second_pub="${second_key}.pub"
printf 'stub\n' > "$first_key"
printf 'sk-ssh-ed25519@openssh.com SECOND second\n' > "$second_pub"
write_registry \
    "$(printf '%s\t%s\t%s\t%s\t%s\t%s' 1001 first "$first_key" "$first_pub" ed25519-sk '')" \
    "$(printf '%s\t%s\t%s\t%s\t%s\t%s' 1002 second "$second_key" "$second_pub" ed25519-sk '')"
export LIST_DETECTED_SERIALS=1001
run_capture env PATH="$MINIMAL_PATH" "$LIST"
assert_status 0 "multiple registry rows should list successfully"
assert_contains "$TEST_STDOUT" "$(expected_list_row 1001 first yes no yes "$first_key")" \
    "detected row should report present and preserve missing pubfile status"
assert_contains "$TEST_STDOUT" "$(expected_list_row 1002 second no yes no "$second_key")" \
    "undetected row should report absent and preserve missing keyfile status"

setup_list_case discovery-failure
write_registry "$(printf '%s\t%s\t%s\t%s\t%s\t%s' \
    1001 failure "$HOME/.ssh/failure" "$HOME/.ssh/failure.pub" ed25519-sk '')"
export LIST_DETECT_STATUS=2
run_capture env PATH="$MINIMAL_PATH" "$LIST"
assert_failure "genuine hardware-discovery failure should fail yk-list"
assert_contains "$TEST_STDERR" "YubiKey hardware discovery failed" \
    "discovery failure should be reported clearly"
assert_not_contains "$TEST_STDOUT" "1001" "failed discovery should not fabricate presence output"

list_source="$(<"$REPO_ROOT/bin/yk-list")"
assert_not_contains "$list_source" "ykman" "yk-list should not call the hardware tool directly"

test_done

#!/usr/bin/env bash
set -euo pipefail

TEST_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/test-common.sh
source "$TEST_DIR/lib/test-common.sh"

test_init

setup_enroll_case() {
    local name="${1:?missing case name}"

    test_case "$name"
    PROJECT="$(copy_runtime_project)"
    REGISTRY="$TEST_CASE_DIR/config/key-registry.tsv"
    export ENROLL_DETECT_MODE=one
    export ENROLL_SERIAL=11111111
    export ENROLL_KEYGEN_STATUS=0
    export ENROLL_KEYGEN_ARGS="$TEST_CASE_DIR/ssh-keygen.args"

    write_project_mock "$PROJECT" bin/yk-detect <<'EOF'
[[ "${1:-}" == "--one" ]]
case "${ENROLL_DETECT_MODE:-one}" in
    one) printf '%s\n' "${ENROLL_SERIAL:-11111111}" ;;
    zero) printf 'ERROR: no YubiKey detected\n' >&2; exit 1 ;;
    multiple) printf 'ERROR: expected exactly one YubiKey, found 2\n' >&2; exit 3 ;;
esac
EOF

    write_mock ssh-keygen <<'EOF'
printf '%s\0' "$@" > "$ENROLL_KEYGEN_ARGS"
if [[ "${ENROLL_KEYGEN_STATUS:-0}" -ne 0 ]]; then
    exit "$ENROLL_KEYGEN_STATUS"
fi

keyfile=""
while [[ "$#" -gt 0 ]]; do
    case "$1" in
        -f) keyfile="$2"; shift 2 ;;
        *) shift ;;
    esac
done

[[ -n "$keyfile" ]]
mkdir -p "$(dirname -- "$keyfile")"
printf 'generated credential stub\n' > "$keyfile"
printf 'sk-ssh-ed25519@openssh.com TESTBLOB generated\n' > "${keyfile}.pub"
EOF
}

write_registry() {
    local row="${1-}"

    mkdir -p "$(dirname -- "$REGISTRY")"
    printf 'serial\tlabel\tkeyfile\tpubfile\ttype\tcomment\n' > "$REGISTRY"
    if [[ -n "$row" ]]; then
        printf '%s\n' "$row" >> "$REGISTRY"
    fi
    chmod 600 "$REGISTRY"
}

setup_enroll_case missing-label
run_capture "$PROJECT/bin/yk-enroll" --no-add
assert_status 64 "missing label should return 64"
assert_file_absent "$REGISTRY"

setup_enroll_case zero-device
export ENROLL_DETECT_MODE=zero
run_capture "$PROJECT/bin/yk-enroll" --label zero --registry "$REGISTRY" --no-add
assert_status 1 "zero devices should fail"
assert_file_absent "$REGISTRY"
assert_file_absent "$ENROLL_KEYGEN_ARGS"

setup_enroll_case multiple-devices
export ENROLL_DETECT_MODE=multiple
run_capture "$PROJECT/bin/yk-enroll" --label multiple --registry "$REGISTRY" --no-add
assert_status 3 "multiple devices should fail"
assert_file_absent "$REGISTRY"
assert_file_absent "$ENROLL_KEYGEN_ARGS"

setup_enroll_case serial-collision
write_registry $'11111111\texisting\t~/.ssh/existing\t~/.ssh/existing.pub\ted25519-sk\t'
before=$(file_digest "$REGISTRY")
run_capture "$PROJECT/bin/yk-enroll" --label new-label --registry "$REGISTRY" --no-add
assert_failure "existing serial should fail"
assert_contains "$TEST_STDERR" 'serial already registered'
assert_file_absent "$ENROLL_KEYGEN_ARGS"
assert_eq "$before" "$(file_digest "$REGISTRY")" "serial collision should not rewrite registry"

setup_enroll_case label-collision
write_registry $'22222222\tused_label\t~/.ssh/existing\t~/.ssh/existing.pub\ted25519-sk\t'
run_capture "$PROJECT/bin/yk-enroll" --label 'used label' --registry "$REGISTRY" --no-add
assert_failure "normalized existing label should fail"
assert_contains "$TEST_STDERR" 'label already exists'
assert_file_absent "$ENROLL_KEYGEN_ARGS"

setup_enroll_case force-collision
write_registry $'11111111\texisting\t~/.ssh/existing\t~/.ssh/existing.pub\ted25519-sk\t'
run_capture "$PROJECT/bin/yk-enroll" --label other --registry "$REGISTRY" --force --no-add
assert_failure "--force must not override registry collisions"
assert_file_absent "$ENROLL_KEYGEN_ARGS"

setup_enroll_case normalized-fresh
run_capture "$PROJECT/bin/yk-enroll" \
    --label 'personal primary!' --registry "$REGISTRY" --comment 'comment with spaces' --no-add
assert_success "fresh normalized enrollment should succeed"
assert_contains "$TEST_STDERR" 'normalized label: personal_primary'
generated_key="$HOME/.ssh/id_ed25519_sk_personal_primary"
assert_file_exists "$generated_key"
assert_file_exists "${generated_key}.pub"
registry_row=$(sed -n '2p' "$REGISTRY")
assert_eq $'11111111\tpersonal_primary\t~/.ssh/id_ed25519_sk_personal_primary\t~/.ssh/id_ed25519_sk_personal_primary.pub\ted25519-sk\tcomment with spaces' \
    "$registry_row" "fresh enrollment should insert one normalized row"
assert_eq 2 "$(wc -l < "$REGISTRY")" "registry should contain one data row"
mapfile -d '' -t keygen_args < "$ENROLL_KEYGEN_ARGS"
assert_eq '-t' "${keygen_args[0]}"
assert_eq 'ed25519-sk' "${keygen_args[1]}"
assert_eq '-f' "${keygen_args[2]}"
assert_eq "$generated_key" "${keygen_args[3]}"
assert_eq '-C' "${keygen_args[4]}"
assert_eq 'personal_primary' "${keygen_args[5]}"

setup_enroll_case keygen-failure
export ENROLL_KEYGEN_STATUS=17
run_capture "$PROJECT/bin/yk-enroll" --label failure --registry "$REGISTRY" --no-add
assert_status 17 "ssh-keygen failure should propagate"
assert_file_exists "$REGISTRY"
assert_eq 1 "$(wc -l < "$REGISTRY")" "failed generation must not insert a row"
assert_file_absent "$HOME/.ssh/id_ed25519_sk_failure"

setup_enroll_case overwrite-protection
existing_key="$HOME/.ssh/existing key"
printf 'original stub\n' > "$existing_key"
printf 'original public\n' > "${existing_key}.pub"
before_key=$(file_digest "$existing_key")
run_capture "$PROJECT/bin/yk-enroll" \
    --label protected --keyfile "$existing_key" --registry "$REGISTRY" --no-add
assert_failure "existing keyfile should be protected"
assert_contains "$TEST_STDERR" 'Refusing to overwrite'
assert_file_absent "$ENROLL_KEYGEN_ARGS"
assert_eq "$before_key" "$(file_digest "$existing_key")" "protected stub must remain unchanged"

setup_enroll_case force-overwrite
forced_key="$HOME/.ssh/forced key"
printf 'old stub\n' > "$forced_key"
printf 'old public\n' > "${forced_key}.pub"
run_capture "$PROJECT/bin/yk-enroll" \
    --label force-label --keyfile "$forced_key" --registry "$REGISTRY" \
    --comment 'literal\ncomment with spaces' --force --no-add
assert_success "--force should retain accepted keyfile replacement semantics"
assert_file_content 'generated credential stub' "$forced_key"
forced_row=$(sed -n '2p' "$REGISTRY")
assert_eq "$(printf '%s\t%s\t%s\t%s\t%s\t%s' \
    11111111 force-label "$forced_key" "${forced_key}.pub" ed25519-sk 'literal\ncomment with spaces')" \
    "$forced_row" "custom paths and comments should survive registry insertion"
assert_eq 2 "$(wc -l < "$REGISTRY")" "forced fresh enrollment should insert exactly one row"

test_done

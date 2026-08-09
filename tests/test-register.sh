#!/usr/bin/env bash
set -euo pipefail

TEST_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/test-common.sh
source "$TEST_DIR/lib/test-common.sh"

REAL_SSH_KEYGEN="$(command -v ssh-keygen)"
test_init

setup_register_base() {
    local name="${1:?missing case name}"

    test_case "$name"
    PROJECT="$(copy_runtime_project)"
    REGISTRY="$TEST_CASE_DIR/config/key-registry.tsv"
    KEYFILE="$HOME/.ssh/existing key"
    PUBFILE="${KEYFILE}.pub"
    PROOF_LOG="$TEST_CASE_DIR/proof.log"

    export REGISTER_DETECT_MODE=one
    export REGISTER_SERIAL=11111111
    export REGISTER_DERIVED_TYPE='sk-ssh-ed25519@openssh.com'
    export REGISTER_DERIVED_BLOB='TESTSKBLOB'
    export REGISTER_SIGN_STATUS=0
    export REGISTER_VERIFY_STATUS=0
    export REGISTER_PROOF_LOG="$PROOF_LOG"

    write_project_mock "$PROJECT" bin/yk-detect <<'EOF'
[[ "${1:-}" == "--one" ]]
case "${REGISTER_DETECT_MODE:-one}" in
    one) printf '%s\n' "${REGISTER_SERIAL:-11111111}" ;;
    zero) printf 'ERROR: no YubiKey detected\n' >&2; exit 1 ;;
    multiple) printf 'ERROR: expected exactly one YubiKey, found 2\n' >&2; exit 3 ;;
esac
EOF
}

install_register_ssh_keygen_mock() {
    write_mock ssh-keygen <<'EOF'
case "${1:-}" in
    -l)
        pubfile=""
        while [[ "$#" -gt 0 ]]; do
            case "$1" in
                -f) pubfile="$2"; shift 2 ;;
                *) shift ;;
            esac
        done
        [[ -n "$pubfile" && -f "$pubfile" ]]
        IFS=$' \t' read -r key_type key_blob _ < "$pubfile" || true
        if [[ -z "${key_type:-}" || -z "${key_blob:-}" || "$key_type" == MALFORMED ]]; then
            exit 1
        fi
        printf '256 SHA256:REGISTERTEST comment (%s)\n' "$key_type"
        ;;
    -y)
        printf '%s %s\n' "$REGISTER_DERIVED_TYPE" "$REGISTER_DERIVED_BLOB"
        ;;
    -Y)
        operation="${2:-}"
        case "$operation" in
            sign)
                printf 'sign\n' >> "$REGISTER_PROOF_LOG"
                if [[ "${REGISTER_SIGN_STATUS:-0}" -ne 0 ]]; then
                    exit "$REGISTER_SIGN_STATUS"
                fi
                challenge="${@: -1}"
                printf 'mock signature\n' > "${challenge}.sig"
                ;;
            verify)
                printf 'verify\n' >> "$REGISTER_PROOF_LOG"
                if [[ "${REGISTER_VERIFY_STATUS:-0}" -ne 0 ]]; then
                    exit "$REGISTER_VERIFY_STATUS"
                fi
                ;;
            *) exit 2 ;;
        esac
        ;;
    *) exit 2 ;;
esac
EOF
}

create_mock_sk_credential() {
    local keyfile="${1:-$KEYFILE}"
    local pubfile="${2:-$PUBFILE}"
    local public_type="${3:-$REGISTER_DERIVED_TYPE}"
    local public_blob="${4:-$REGISTER_DERIVED_BLOB}"

    mkdir -p "$(dirname -- "$keyfile")" "$(dirname -- "$pubfile")"
    printf 'persistent mock credential stub\n' > "$keyfile"
    printf '%s %s public comment ignored\n' "$public_type" "$public_blob" > "$pubfile"
    chmod 600 "$keyfile"
    chmod 644 "$pubfile"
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

setup_register_base usage
install_register_ssh_keygen_mock
run_capture "$PROJECT/bin/yk-register"
assert_status 64 "missing label and keyfile should return 64"
run_capture "$PROJECT/bin/yk-register" --label label
assert_status 64 "missing keyfile should return 64"
run_capture "$PROJECT/bin/yk-register" --label label /absolute/one /absolute/two
assert_status 64 "extra positional argument should return 64"
run_capture "$PROJECT/bin/yk-register" --label label relative-key
assert_status 64 "relative keyfile should return 64"
run_capture "$PROJECT/bin/yk-register" --label label --comment $'bad\tcomment' /absolute/key
assert_status 64 "TSV-breaking comment should return 64"
run_capture "$PROJECT/bin/yk-register" --label label --pubfile $'/absolute/bad\npublic' /absolute/key
assert_status 64 "TSV-breaking public path should return 64"

setup_register_base zero-device
install_register_ssh_keygen_mock
create_mock_sk_credential
export REGISTER_DETECT_MODE=zero
run_capture "$PROJECT/bin/yk-register" --label zero --registry "$REGISTRY" "$KEYFILE"
assert_status 1 "zero devices should fail"
assert_file_absent "$REGISTRY"
assert_file_absent "$PROOF_LOG"

setup_register_base multiple-devices
install_register_ssh_keygen_mock
create_mock_sk_credential
export REGISTER_DETECT_MODE=multiple
run_capture "$PROJECT/bin/yk-register" --label multiple --registry "$REGISTRY" "$KEYFILE"
assert_status 3 "multiple devices should fail"
assert_contains "$TEST_STDERR" 'leave only the intended YubiKey inserted'
assert_file_absent "$REGISTRY"
assert_file_absent "$PROOF_LOG"

setup_register_base missing-files
install_register_ssh_keygen_mock
run_capture "$PROJECT/bin/yk-register" --label missing --registry "$REGISTRY" "$KEYFILE"
assert_failure "missing stub should fail"
assert_contains "$TEST_STDERR" 'credential stub is not a readable regular file'
printf 'stub\n' > "$KEYFILE"
run_capture "$PROJECT/bin/yk-register" --label missing --registry "$REGISTRY" "$KEYFILE"
assert_failure "missing public file should fail"
assert_contains "$TEST_STDERR" 'public key is not a readable regular file'
assert_file_absent "$REGISTRY"

setup_register_base malformed-public
install_register_ssh_keygen_mock
printf 'stub\n' > "$KEYFILE"
printf 'MALFORMED\n' > "$PUBFILE"
run_capture "$PROJECT/bin/yk-register" --label malformed --registry "$REGISTRY" "$KEYFILE"
assert_failure "malformed public key should fail"
assert_contains "$TEST_STDERR" 'invalid OpenSSH public key'
assert_file_absent "$REGISTRY"

setup_register_base software-key
"$REAL_SSH_KEYGEN" -q -t ed25519 -N '' -f "$KEYFILE"
run_capture "$PROJECT/bin/yk-register" --label software --registry "$REGISTRY" "$KEYFILE"
assert_failure "ordinary software key should be rejected"
assert_contains "$TEST_STDERR" 'not a supported OpenSSH security-key credential'
assert_file_absent "$REGISTRY"

setup_register_base mismatch
install_register_ssh_keygen_mock
create_mock_sk_credential "$KEYFILE" "$PUBFILE" "$REGISTER_DERIVED_TYPE" OTHERBLOB
run_capture "$PROJECT/bin/yk-register" --label mismatch --registry "$REGISTRY" "$KEYFILE"
assert_failure "derived identity/public mismatch should fail"
assert_contains "$TEST_STDERR" 'do not identify the same key'
assert_file_absent "$REGISTRY"

setup_register_base unsupported
install_register_ssh_keygen_mock
export REGISTER_DERIVED_TYPE=ssh-rsa
export REGISTER_DERIVED_BLOB=RSABLOB
create_mock_sk_credential "$KEYFILE" "$PUBFILE" ssh-rsa RSABLOB
run_capture "$PROJECT/bin/yk-register" --label unsupported --registry "$REGISTRY" "$KEYFILE"
assert_failure "unsupported key type should fail"
assert_contains "$TEST_STDERR" 'not a supported OpenSSH security-key credential'
assert_file_absent "$REGISTRY"

setup_register_base serial-collision
install_register_ssh_keygen_mock
create_mock_sk_credential
other_pub="$HOME/.ssh/other.pub"
printf '%s %s existing\n' "$REGISTER_DERIVED_TYPE" OTHERBLOB > "$other_pub"
write_registry "$(printf '%s\t%s\t%s\t%s\t%s\t%s' \
    11111111 existing "$HOME/.ssh/other" "$other_pub" ed25519-sk old)"
before=$(file_digest "$REGISTRY")
run_capture "$PROJECT/bin/yk-register" --label candidate --registry "$REGISTRY" "$KEYFILE"
assert_failure "same serial with different identity should fail before proof"
assert_contains "$TEST_STDERR" 'already registered with different identity or metadata'
assert_file_absent "$PROOF_LOG"
assert_eq "$before" "$(file_digest "$REGISTRY")" "collision must not rewrite registry"

setup_register_base label-collision
install_register_ssh_keygen_mock
create_mock_sk_credential
write_registry "$(printf '%s\t%s\t%s\t%s\t%s\t%s' \
    22222222 used-label "$KEYFILE" "$PUBFILE" ed25519-sk old)"
run_capture "$PROJECT/bin/yk-register" --label used-label --registry "$REGISTRY" "$KEYFILE"
assert_failure "same label on another serial should fail before proof"
assert_contains "$TEST_STDERR" 'already associated with YubiKey serial 22222222'
assert_file_absent "$PROOF_LOG"

setup_register_base metadata-collision
install_register_ssh_keygen_mock
create_mock_sk_credential
write_registry "$(printf '%s\t%s\t%s\t%s\t%s\t%s' \
    11111111 same-label "$HOME/.ssh/different path" "$PUBFILE" ed25519-sk old)"
run_capture "$PROJECT/bin/yk-register" --label same-label --registry "$REGISTRY" "$KEYFILE"
assert_failure "same identity with different stored metadata should fail"
assert_file_absent "$PROOF_LOG"

setup_register_base sign-failure
install_register_ssh_keygen_mock
create_mock_sk_credential
export REGISTER_SIGN_STATUS=18
run_capture "$PROJECT/bin/yk-register" --label sign-failure --registry "$REGISTRY" "$KEYFILE"
assert_failure "signing failure should fail registration"
assert_contains "$TEST_STDERR" 'signing proof failed'
assert_file_absent "$REGISTRY"
assert_no_files_matching "$TMPDIR" 'ssh-yubikit-register.*'

setup_register_base verify-failure
install_register_ssh_keygen_mock
create_mock_sk_credential
export REGISTER_VERIFY_STATUS=19
run_capture "$PROJECT/bin/yk-register" --label verify-failure --registry "$REGISTRY" "$KEYFILE"
assert_failure "verification failure should fail registration"
assert_contains "$TEST_STDERR" 'signature verification failed'
assert_file_absent "$REGISTRY"
assert_file_content $'sign\nverify' "$PROOF_LOG"
assert_no_files_matching "$TMPDIR" 'ssh-yubikit-register.*'

setup_register_base success-exact
install_register_ssh_keygen_mock
custom_pub="$HOME/.ssh/custom public.pub"
custom_registry="$TEST_CASE_DIR/config path/custom registry.tsv"
REGISTRY="$custom_registry"
create_mock_sk_credential "$KEYFILE" "$custom_pub"
key_before=$(file_digest "$KEYFILE")
pub_before=$(file_digest "$custom_pub")
key_stat_before=$(stat -c '%a|%s|%Y' "$KEYFILE")
pub_stat_before=$(stat -c '%a|%s|%Y' "$custom_pub")
run_capture "$PROJECT/bin/yk-register" \
    --label 'existing primary' --pubfile "$custom_pub" --registry "$custom_registry" \
    --comment 'comment with spaces' "$KEYFILE"
assert_success "successful simulated proof should insert"
assert_file_exists "$custom_registry"
row=$(sed -n '2p' "$custom_registry")
assert_eq "$(printf '%s\t%s\t%s\t%s\t%s\t%s' \
    11111111 existing_primary "$KEYFILE" "$custom_pub" ed25519-sk 'comment with spaces')" \
    "$row" "custom pubfile, registry, label, and comment should be stored"
assert_file_content $'sign\nverify' "$PROOF_LOG"
assert_eq "$key_before" "$(file_digest "$KEYFILE")" "stub content must remain unchanged"
assert_eq "$pub_before" "$(file_digest "$custom_pub")" "public content must remain unchanged"
assert_eq "$key_stat_before" "$(stat -c '%a|%s|%Y' "$KEYFILE")" "stub metadata must remain unchanged"
assert_eq "$pub_stat_before" "$(stat -c '%a|%s|%Y' "$custom_pub")" "public metadata must remain unchanged"
assert_no_files_matching "$TMPDIR" 'ssh-yubikit-register.*'

registry_before=$(file_digest "$custom_registry")
: > "$PROOF_LOG"
run_capture "$PROJECT/bin/yk-register" \
    --label 'existing primary' --pubfile "$custom_pub" --registry "$custom_registry" \
    --comment 'a different ignored comment' "$KEYFILE"
assert_success "exact registration should remain idempotent after proof"
assert_contains "$TEST_STDOUT" 'already registered and live proof succeeded'
assert_file_content $'sign\nverify' "$PROOF_LOG"
assert_eq "$registry_before" "$(file_digest "$custom_registry")" "exact registration must not rewrite registry"
assert_no_files_matching "$TMPDIR" 'ssh-yubikit-register.*'

test_done

#!/usr/bin/env bash
set -euo pipefail

TEST_SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/test-common.sh
source "$TEST_SCRIPT_DIR/lib/test-common.sh"

test_init

setup_agent_case() {
    test_case "$1"
    AGENT_PROJECT="$(copy_runtime_project)"
    AGENT_ENSURE="$AGENT_PROJECT/bin/yk-agent-ensure"
    AGENT_REGISTRY="$TEST_CASE_DIR/registry.tsv"
    AGENT_STATE="$TEST_CASE_DIR/agent-identities"
    AGENT_ADD_LOG="$TEST_CASE_DIR/ssh-add.log"
    export AGENT_DETECTED_SERIALS=""
    export AGENT_ADD_MODE="confirm"
    export AGENT_FAIL_KEY_PATTERN=""
    export AGENT_STATE AGENT_ADD_LOG
    export SSH_AUTH_SOCK="$TEST_CASE_DIR/agent.sock"
    export YUBIKIT_REGISTRY="$AGENT_REGISTRY"

    write_project_mock "$AGENT_PROJECT" bin/yk-detect <<'EOF'
if [[ -n ${AGENT_DETECT_STATUS:-} ]]; then
    exit "$AGENT_DETECT_STATUS"
fi
if [[ -n ${AGENT_DETECTED_SERIALS:-} ]]; then
    printf '%s\n' "$AGENT_DETECTED_SERIALS"
fi
EOF

    write_mock ssh-keygen <<'EOF'
if [[ ${1:-} == -l ]]; then
    keyfile=""
    while (($#)); do
        if [[ $1 == -f ]]; then
            keyfile=$2
            break
        fi
        shift
    done
    [[ -n $keyfile && -r $keyfile ]] || exit 1
    read -r key_type key_blob _ < "$keyfile" || exit 1
    [[ -n $key_type && -n $key_blob && $key_type != MALFORMED ]] || exit 1
    printf '256 SHA256:test test (%s)\n' "$key_type"
    exit 0
fi
exit 2
EOF

    write_mock ssh-add <<'EOF'
if [[ ${1:-} == -L ]]; then
    case ${AGENT_LIST_MODE:-normal} in
        broken)
            printf 'Error connecting to agent\n' >&2
            exit 2
            ;;
        normal)
            if [[ ! -s $AGENT_STATE ]]; then
                printf 'The agent has no identities.\n' >&2
                exit 1
            fi
            cat -- "$AGENT_STATE"
            exit 0
            ;;
    esac
fi

keyfile=${1:-}
printf '%s\n' "$keyfile" >> "$AGENT_ADD_LOG"
if [[ -n ${AGENT_FAIL_KEY_PATTERN:-} && $keyfile == *"$AGENT_FAIL_KEY_PATTERN"* ]]; then
    exit 9
fi
if [[ ${AGENT_ADD_MODE:-confirm} == confirm ]]; then
    cat -- "${keyfile}.pub" >> "$AGENT_STATE"
fi
exit 0
EOF

    printf 'serial\tlabel\tkeyfile\tpubfile\ttype\tcomment\n' > "$AGENT_REGISTRY"
    chmod 600 "$AGENT_REGISTRY"
}

add_registered_identity() {
    local serial=$1
    local label=$2
    local blob=$3
    local keyfile="$HOME/.ssh/${label}"
    local pubfile="${keyfile}.pub"

    printf 'stub for %s\n' "$serial" > "$keyfile"
    printf 'sk-ssh-ed25519@openssh.com %s registry-comment-%s\n' "$blob" "$serial" > "$pubfile"
    printf '%s\t%s\t%s\t%s\ted25519-sk\tidentity %s\n' \
        "$serial" "$label" "$keyfile" "$pubfile" "$serial" >> "$AGENT_REGISTRY"
}

setup_agent_case unset-sock
unset SSH_AUTH_SOCK
run_capture "$AGENT_ENSURE"
assert_failure "unset SSH_AUTH_SOCK fails"
assert_contains "$TEST_STDERR" "SSH_AUTH_SOCK is not set" "unset socket error is actionable"

setup_agent_case broken-agent
export AGENT_LIST_MODE=broken
run_capture "$AGENT_ENSURE"
assert_failure "broken agent fails"
assert_contains "$TEST_STDERR" "ssh-agent is running" "broken agent error is actionable"

setup_agent_case empty-unregistered
export AGENT_LIST_MODE=normal
export AGENT_DETECTED_SERIALS=9001
run_capture "$AGENT_ENSURE"
assert_failure "unregistered inserted hardware is insufficient"
assert_contains "$TEST_STDERR" "no currently inserted YubiKey is registered" "unregistered hardware is explained"
assert_file_absent "$AGENT_ADD_LOG" "unregistered hardware is not added"

setup_agent_case missing-stub
export AGENT_LIST_MODE=normal
export AGENT_DETECTED_SERIALS=1001
add_registered_identity 1001 missing ABC1
rm -- "$HOME/.ssh/missing"
run_capture "$AGENT_ENSURE"
assert_failure "missing sole stub fails"
assert_contains "$TEST_STDERR" "credential stub not found" "missing stub is reported"

setup_agent_case malformed-public
export AGENT_LIST_MODE=normal
export AGENT_DETECTED_SERIALS=1001
add_registered_identity 1001 malformed ABC1
printf 'MALFORMED key\n' > "$HOME/.ssh/malformed.pub"
run_capture "$AGENT_ENSURE"
assert_failure "malformed sole public key fails"
assert_contains "$TEST_STDERR" "invalid public key" "malformed public key is reported"

setup_agent_case already-loaded
export AGENT_LIST_MODE=normal
export AGENT_DETECTED_SERIALS=1001
add_registered_identity 1001 loaded ABC1
printf 'sk-ssh-ed25519@openssh.com ABC1 a-different-agent-comment\n' > "$AGENT_STATE"
run_capture "$AGENT_ENSURE"
assert_status 0 "already-loaded identity succeeds"
assert_contains "$TEST_STDERR" "already loaded" "already-loaded state is reported"
assert_file_absent "$AGENT_ADD_LOG" "already-loaded identity is not re-added"

setup_agent_case add-and-confirm
export AGENT_LIST_MODE=normal
export AGENT_DETECTED_SERIALS=1001
add_registered_identity 1001 addme ABC1
run_capture "$AGENT_ENSURE"
assert_status 0 "missing identity can be added and confirmed"
assert_file_content "$HOME/.ssh/addme" "$AGENT_ADD_LOG" "registered stub is passed to ssh-add"
assert_contains "$(<"$AGENT_STATE")" "ABC1" "refreshed listing contains expected identity"

setup_agent_case add-without-confirmation
export AGENT_LIST_MODE=normal
export AGENT_ADD_MODE=no-confirm
export AGENT_DETECTED_SERIALS=1001
add_registered_identity 1001 unconfirmed ABC1
run_capture "$AGENT_ENSURE"
assert_failure "ssh-add success without refreshed identity fails"
assert_contains "$TEST_STDERR" "was not found in ssh-agent" "missing confirmation is reported"

setup_agent_case two-successful
export AGENT_LIST_MODE=normal
export AGENT_DETECTED_SERIALS=$'1001\n1002'
add_registered_identity 1001 first ABC1
add_registered_identity 1002 second ABC2
run_capture "$AGENT_ENSURE"
assert_status 0 "two registered identities succeed"
assert_eq 2 "$(wc -l < "$AGENT_ADD_LOG")" "all registered detected identities are attempted"
assert_contains "$(<"$AGENT_STATE")" "ABC1" "first identity is available"
assert_contains "$(<"$AGENT_STATE")" "ABC2" "second identity is available"

setup_agent_case mixed-result
export AGENT_LIST_MODE=normal
export AGENT_DETECTED_SERIALS=$'1001\n1002'
export AGENT_FAIL_KEY_PATTERN=first
add_registered_identity 1001 first ABC1
add_registered_identity 1002 second ABC2
run_capture "$AGENT_ENSURE"
assert_status 0 "one usable identity makes aggregate result successful"
assert_eq 2 "$(wc -l < "$AGENT_ADD_LOG")" "failure does not prevent remaining attempts"
assert_contains "$TEST_STDERR" "ssh-add failed" "partial failure is warned"
assert_contains "$(<"$AGENT_STATE")" "ABC2" "successful peer remains usable"

setup_agent_case all-fail
export AGENT_LIST_MODE=normal
export AGENT_DETECTED_SERIALS=$'1001\n1002'
export AGENT_FAIL_KEY_PATTERN="$HOME/.ssh/"
add_registered_identity 1001 first ABC1
add_registered_identity 1002 second ABC2
run_capture "$AGENT_ENSURE"
assert_failure "zero usable matching identities fails aggregate contract"
assert_eq 2 "$(wc -l < "$AGENT_ADD_LOG")" "all failing peers are attempted"
assert_contains "$TEST_STDERR" "no inserted registered YubiKey identity is usable" "aggregate failure is clear"

test_done

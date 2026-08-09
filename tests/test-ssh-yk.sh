#!/usr/bin/env bash
set -euo pipefail

TEST_SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/test-common.sh
source "$TEST_SCRIPT_DIR/lib/test-common.sh"

test_init

setup_ssh_case() {
    test_case "$1"
    SSH_PROJECT="$(copy_runtime_project)"
    SSH_WRAPPER="$SSH_PROJECT/bin/ssh-yk"
    SSH_CALL_LOG="$TEST_CASE_DIR/ssh.args"
    ENSURE_CALL_LOG="$TEST_CASE_DIR/ensure.calls"
    export SSH_CALL_LOG ENSURE_CALL_LOG

    write_project_mock "$SSH_PROJECT" bin/yk-agent-ensure <<'EOF'
printf 'ensure\n' >> "$ENSURE_CALL_LOG"
exit "${ENSURE_STATUS:-0}"
EOF
    write_mock ssh <<'EOF'
printf '%s\0' "$@" > "$SSH_CALL_LOG"
exit "${SSH_TEST_STATUS:-0}"
EOF
}

setup_ssh_case ensure-fails
export ENSURE_STATUS=23 SSH_TEST_STATUS=0
run_capture "$SSH_WRAPPER" example.test
assert_status 23 "ensure failure propagates"
assert_file_absent "$SSH_CALL_LOG" "ssh is not invoked after ensure failure"

setup_ssh_case exact-forwarding
export ENSURE_STATUS=0 SSH_TEST_STATUS=47
expected_args=(-p 2222 -J 'jump host' -L '127.0.0.1:1000:remote host:22' -R '2000:local host:22' -o 'UserKnownHostsFile=/tmp/path with spaces' host -- 'printf' 'two words')
run_capture "$SSH_WRAPPER" "${expected_args[@]}"
assert_status 47 "OpenSSH exit status propagates through exec"
mapfile -d '' -t actual_args < "$SSH_CALL_LOG"
assert_eq "${#expected_args[@]}" "${#actual_args[@]}" "argument count is preserved"
for index in "${!expected_args[@]}"; do
    assert_eq "${expected_args[$index]}" "${actual_args[$index]}" "argument $index is preserved exactly"
done
assert_file_content ensure "$ENSURE_CALL_LOG" "ensure runs exactly once"

setup_ssh_case missing-ensure
rm -- "$SSH_PROJECT/bin/yk-agent-ensure"
run_capture "$SSH_WRAPPER" host
assert_failure "missing ensure command fails"
assert_contains "$TEST_STDERR" "not found or not executable" "missing ensure error is clear"
assert_file_absent "$SSH_CALL_LOG" "missing ensure prevents ssh"

setup_ssh_case non-executable-ensure
chmod 644 "$SSH_PROJECT/bin/yk-agent-ensure"
run_capture "$SSH_WRAPPER" host
assert_failure "non-executable ensure command fails"
assert_contains "$TEST_STDERR" "not found or not executable" "non-executable ensure error is clear"

setup_ssh_case missing-ssh
minimal_path="$TEST_CASE_DIR/minimal-bin"
mkdir -p "$minimal_path"
ln -s "$(command -v bash)" "$minimal_path/bash"
ln -s "$(command -v dirname)" "$minimal_path/dirname"
PATH=$minimal_path run_capture "$SSH_WRAPPER" host
assert_failure "missing ssh dependency fails"
assert_contains "$TEST_STDERR" "ssh not found" "missing ssh error is clear"

wrapper_source=$(<"$REPO_ROOT/bin/ssh-yk")
assert_not_contains "$wrapper_source" "ykman" "wrapper contains no hardware discovery"
assert_not_contains "$wrapper_source" "ssh-add" "wrapper contains no agent implementation"
assert_not_contains "$wrapper_source" "registry" "wrapper contains no registry parsing"
assert_not_contains "$wrapper_source" "ForwardAgent" "wrapper contains no forwarding policy"
assert_not_contains "$wrapper_source" "Host " "wrapper contains no host policy"

test_done

#!/usr/bin/env bash

TEST_LIB_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
TEST_DIR="$(cd -- "$TEST_LIB_DIR/.." && pwd)"
REPO_ROOT="$(cd -- "$TEST_DIR/.." && pwd)"
TEST_SYSTEM_PATH="${PATH:-/usr/bin:/bin}"
TEST_ASSERTIONS=0
TEST_TMP_ROOT=""
TEST_CASE_DIR=""
TEST_MOCK_BIN=""
TEST_STATUS=0
TEST_STDOUT=""
TEST_STDERR=""

test_fail() {
    printf 'ASSERTION FAILED: %s\n' "$*" >&2
    return 1
}

test_cleanup() {
    local status="$?"

    trap - EXIT HUP INT TERM
    if [[ -n "$TEST_TMP_ROOT" && "$TEST_TMP_ROOT" == /tmp/ssh-yubikit-tests.* ]]; then
        rm -rf -- "$TEST_TMP_ROOT"
    fi
    exit "$status"
}

test_init() {
    TEST_TMP_ROOT="$(mktemp -d /tmp/ssh-yubikit-tests.XXXXXX)"
    trap test_cleanup EXIT
    trap 'exit 129' HUP
    trap 'exit 130' INT
    trap 'exit 143' TERM
}

test_case() {
    local name="${1:-case}"

    TEST_CASE_DIR="$TEST_TMP_ROOT/$name"
    TEST_MOCK_BIN="$TEST_CASE_DIR/mock-bin"
    mkdir -p "$TEST_MOCK_BIN" "$TEST_CASE_DIR/home/.ssh" "$TEST_CASE_DIR/home/.config" "$TEST_CASE_DIR/tmp"

    export HOME="$TEST_CASE_DIR/home"
    export XDG_CONFIG_HOME="$HOME/.config"
    export TMPDIR="$TEST_CASE_DIR/tmp"
    export PATH="$TEST_MOCK_BIN:$TEST_SYSTEM_PATH"
    unset YUBIKIT_CONFIG_HOME YUBIKIT_REGISTRY YUBIKIT_SSH_DIR SSH_AUTH_SOCK
}

copy_runtime_project() {
    local destination="${1:-$TEST_CASE_DIR/project}"

    mkdir -p "$destination"
    cp -a "$REPO_ROOT/bin" "$destination/bin"
    cp -a "$REPO_ROOT/lib" "$destination/lib"
    printf '%s\n' "$destination"
}

copy_full_project() {
    local destination="${1:-$TEST_CASE_DIR/project}"

    mkdir -p "$destination"
    cp -a \
        "$REPO_ROOT/AGENTS.md" \
        "$REPO_ROOT/README.md" \
        "$REPO_ROOT/bin" \
        "$REPO_ROOT/install" \
        "$REPO_ROOT/install.sh" \
        "$REPO_ROOT/lib" \
        "$REPO_ROOT/templates" \
        "$destination/"
    printf '%s\n' "$destination"
}

write_file() {
    local path="${1:?missing file path}"

    mkdir -p "$(dirname -- "$path")"
    command cat > "$path"
}

write_mock() {
    local name="${1:?missing mock name}"
    local path="$TEST_MOCK_BIN/$name"

    {
        printf '%s\n' '#!/usr/bin/env bash' 'set -euo pipefail'
        command cat
    } > "$path"
    chmod 755 "$path"
}

write_project_mock() {
    local project="${1:?missing project path}"
    local relative_path="${2:?missing project mock path}"
    local path="$project/$relative_path"

    mkdir -p "$(dirname -- "$path")"
    {
        printf '%s\n' '#!/usr/bin/env bash' 'set -euo pipefail'
        command cat
    } > "$path"
    chmod 755 "$path"
}

run_capture() {
    local stdout_file="$TEST_CASE_DIR/stdout"
    local stderr_file="$TEST_CASE_DIR/stderr"

    : > "$stdout_file"
    : > "$stderr_file"

    if "$@" > "$stdout_file" 2> "$stderr_file"; then
        TEST_STATUS=0
    else
        TEST_STATUS="$?"
    fi

    TEST_STDOUT="$(< "$stdout_file")"
    TEST_STDERR="$(< "$stderr_file")"
    return 0
}

assert_eq() {
    local expected="${1-}"
    local actual="${2-}"
    local message="${3:-values differ}"

    TEST_ASSERTIONS=$((TEST_ASSERTIONS + 1))
    [[ "$actual" == "$expected" ]] || test_fail "$message (expected '$expected', got '$actual')"
}

assert_ne() {
    local unexpected="${1-}"
    local actual="${2-}"
    local message="${3:-values unexpectedly equal}"

    TEST_ASSERTIONS=$((TEST_ASSERTIONS + 1))
    [[ "$actual" != "$unexpected" ]] || test_fail "$message (both were '$actual')"
}

assert_status() {
    local expected="${1:?missing expected status}"
    local message="${2:-unexpected exit status}"

    assert_eq "$expected" "$TEST_STATUS" "$message"
}

assert_success() {
    assert_status 0 "${1:-command should succeed}"
}

assert_failure() {
    local message="${1:-command should fail}"

    TEST_ASSERTIONS=$((TEST_ASSERTIONS + 1))
    [[ "$TEST_STATUS" -ne 0 ]] || test_fail "$message"
}

assert_contains() {
    local text="${1-}"
    local expected="${2-}"
    local message="${3:-expected text not found}"

    TEST_ASSERTIONS=$((TEST_ASSERTIONS + 1))
    [[ "$text" == *"$expected"* ]] || test_fail "$message (missing '$expected')"
}

assert_not_contains() {
    local text="${1-}"
    local unexpected="${2-}"
    local message="${3:-unexpected text found}"

    TEST_ASSERTIONS=$((TEST_ASSERTIONS + 1))
    [[ "$text" != *"$unexpected"* ]] || test_fail "$message (found '$unexpected')"
}

assert_file_exists() {
    local path="${1:?missing path}"

    TEST_ASSERTIONS=$((TEST_ASSERTIONS + 1))
    [[ -f "$path" ]] || test_fail "expected file to exist: $path"
}

assert_file_absent() {
    local path="${1:?missing path}"

    TEST_ASSERTIONS=$((TEST_ASSERTIONS + 1))
    [[ ! -e "$path" && ! -L "$path" ]] || test_fail "expected path to be absent: $path"
}

assert_dir_exists() {
    local path="${1:?missing path}"

    TEST_ASSERTIONS=$((TEST_ASSERTIONS + 1))
    [[ -d "$path" ]] || test_fail "expected directory to exist: $path"
}

assert_mode() {
    local expected="${1:?missing expected mode}"
    local path="${2:?missing path}"
    local actual

    actual="$(stat -c '%a' "$path")"
    assert_eq "$expected" "$actual" "unexpected mode for $path"
}

assert_file_content() {
    local expected="${1-}"
    local path="${2:?missing path}"
    local actual

    actual="$(< "$path")"
    assert_eq "$expected" "$actual" "unexpected content in $path"
}

assert_files_equal() {
    local first="${1:?missing first file}"
    local second="${2:?missing second file}"

    TEST_ASSERTIONS=$((TEST_ASSERTIONS + 1))
    cmp -s "$first" "$second" || test_fail "files differ: $first and $second"
}

file_digest() {
    local path="${1:?missing path}"

    sha256sum "$path" | awk '{ print $1 }'
}

assert_no_files_matching() {
    local directory="${1:?missing directory}"
    local pattern="${2:?missing pattern}"
    local found=""

    found="$(find "$directory" -maxdepth 1 -name "$pattern" -print -quit)"
    TEST_ASSERTIONS=$((TEST_ASSERTIONS + 1))
    [[ -z "$found" ]] || test_fail "unexpected temporary artifact: $found"
}

test_done() {
    printf '  %s assertions\n' "$TEST_ASSERTIONS"
}

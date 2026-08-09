#!/usr/bin/env bash
set -euo pipefail

TEST_SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/test-common.sh
source "$TEST_SCRIPT_DIR/lib/test-common.sh"

test_init

# Runtime publication rollback was adversarially validated for the installer
# milestone. It remains a manual fault-injection check: the persistent suite
# exercises the visible ownership and preflight guarantees without adding a
# production-only failure switch or replacing core filesystem commands.

commands=(ssh-yk yk-agent-ensure yk-detect yk-enroll yk-list yk-register)
libraries=(common.sh registry.sh)

assert_install_inventory() {
    local prefix=$1
    local command_name library

    assert_dir_exists "$prefix/bin"
    assert_dir_exists "$prefix/libexec/ssh-yubikit/bin"
    assert_dir_exists "$prefix/libexec/ssh-yubikit/lib"
    assert_file_exists "$prefix/libexec/ssh-yubikit/.ssh-yubikit-owned"
    assert_mode 644 "$prefix/libexec/ssh-yubikit/.ssh-yubikit-owned"

    for command_name in "${commands[@]}"; do
        assert_file_exists "$prefix/bin/$command_name"
        assert_mode 755 "$prefix/bin/$command_name"
        assert_file_exists "$prefix/libexec/ssh-yubikit/bin/$command_name"
        assert_mode 755 "$prefix/libexec/ssh-yubikit/bin/$command_name"
    done

    for library in "${libraries[@]}"; do
        assert_file_exists "$prefix/libexec/ssh-yubikit/lib/$library"
        assert_mode 644 "$prefix/libexec/ssh-yubikit/lib/$library"
    done

    assert_eq 6 "$(find "$prefix/bin" -maxdepth 1 -type f -name 'ssh-yk' -o -type f -name 'yk-*' | wc -l)" \
        "exactly six public command files are installed"
    assert_eq 6 "$(find "$prefix/libexec/ssh-yubikit/bin" -maxdepth 1 -type f | wc -l)" \
        "private runtime contains exactly six commands"
    assert_eq 2 "$(find "$prefix/libexec/ssh-yubikit/lib" -maxdepth 1 -type f | wc -l)" \
        "private runtime contains exactly two libraries"
}

setup_install_case() {
    test_case "$1"
    INSTALL_PREFIX="$TEST_CASE_DIR/prefix"
    CONFIG_SENTINEL="$XDG_CONFIG_HOME/ssh-yubikit/sentinel"
    SSH_SENTINEL="$HOME/.ssh/sentinel"
    mkdir -p "$(dirname -- "$CONFIG_SENTINEL")"
    printf 'persistent config sentinel\\n\n' > "$CONFIG_SENTINEL"
    printf 'persistent ssh sentinel\\t\n' > "$SSH_SENTINEL"
    CONFIG_DIGEST=$(file_digest "$CONFIG_SENTINEL")
    SSH_DIGEST=$(file_digest "$SSH_SENTINEL")
}

assert_state_sentinels_unchanged() {
    assert_eq "$CONFIG_DIGEST" "$(file_digest "$CONFIG_SENTINEL")" "config state is unchanged"
    assert_eq "$SSH_DIGEST" "$(file_digest "$SSH_SENTINEL")" "SSH state is unchanged"
}

setup_install_case clean
run_capture "$REPO_ROOT/install.sh" --prefix "$INSTALL_PREFIX"
assert_status 0 "clean install succeeds"
assert_contains "$TEST_STDERR" "not on PATH" "live install warns when prefix bin is absent from PATH"
assert_install_inventory "$INSTALL_PREFIX"
assert_state_sentinels_unchanged

run_capture "$INSTALL_PREFIX/bin/yk-list" --help
assert_status 0 "installed command locates private libraries"
assert_contains "$TEST_STDOUT" "Usage: yk-list" "installed command executes expected runtime"

launcher_args_log="$TEST_CASE_DIR/launcher.args"
export INSTALL_LAUNCHER_ARGS_LOG="$launcher_args_log"
write_file "$INSTALL_PREFIX/libexec/ssh-yubikit/bin/ssh-yk" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\0' "$@" > "$INSTALL_LAUNCHER_ARGS_LOG"
exit 37
EOF
chmod 755 "$INSTALL_PREFIX/libexec/ssh-yubikit/bin/ssh-yk"
launcher_args=(host -p 2222 -- 'remote command' 'argument with spaces')
run_capture "$INSTALL_PREFIX/bin/ssh-yk" "${launcher_args[@]}"
assert_status 37 "public launcher preserves private command exit status"
mapfile -d '' -t launcher_actual < "$launcher_args_log"
assert_eq "${#launcher_args[@]}" "${#launcher_actual[@]}" "public launcher preserves argument count"
for index in "${!launcher_args[@]}"; do
    assert_eq "${launcher_args[$index]}" "${launcher_actual[$index]}" "launcher argument $index is exact"
done

printf 'stale private file\n' > "$INSTALL_PREFIX/libexec/ssh-yubikit/stale"
printf 'unrelated public file\n' > "$INSTALL_PREFIX/bin/unrelated"
run_capture "$REPO_ROOT/install.sh" --prefix "$INSTALL_PREFIX"
assert_status 0 "reinstall succeeds"
assert_file_absent "$INSTALL_PREFIX/libexec/ssh-yubikit/stale"
assert_file_content "unrelated public file" "$INSTALL_PREFIX/bin/unrelated"
assert_files_equal "$REPO_ROOT/bin/ssh-yk" "$INSTALL_PREFIX/libexec/ssh-yubikit/bin/ssh-yk"
assert_state_sentinels_unchanged

setup_install_case prefix-with-spaces
space_prefix="$TEST_CASE_DIR/prefix with spaces"
run_capture "$REPO_ROOT/install.sh" --prefix "$space_prefix"
assert_status 0 "prefix containing spaces installs"
run_capture "$space_prefix/bin/yk-list" --help
assert_status 0 "launcher works from prefix containing spaces"
assert_contains "$TEST_STDOUT" "Usage: yk-list" "space-prefix command locates libraries"

setup_install_case destdir
stage="$TEST_CASE_DIR/package root"
env_prefix="$TEST_CASE_DIR/ignored environment prefix"
env_dest="$TEST_CASE_DIR/ignored environment dest"
PREFIX=$env_prefix DESTDIR=$env_dest run_capture \
    "$REPO_ROOT/install.sh" --prefix /usr/local --destdir "$stage"
assert_status 0 "CLI prefix and destdir override environment values"
assert_install_inventory "$stage/usr/local"
assert_file_absent "$env_dest$env_prefix"
assert_not_contains "$TEST_STDERR" "not on PATH" "DESTDIR install emits no live PATH warning"
assert_not_contains "$(<"$stage/usr/local/bin/ssh-yk")" "$stage" "DESTDIR is not embedded in launcher"
run_capture "$stage/usr/local/bin/yk-list" --help
assert_status 0 "staged complete-prefix layout is internally usable"

setup_install_case environment-values
env_live_prefix="$TEST_CASE_DIR/environment prefix"
PATH="$env_live_prefix/bin:$PATH" PREFIX=$env_live_prefix DESTDIR= run_capture "$REPO_ROOT/install.sh"
assert_status 0 "PREFIX environment value is supported"
assert_file_exists "$env_live_prefix/bin/ssh-yk"
assert_not_contains "$TEST_STDERR" "not on PATH" "exact PATH component suppresses warning"

setup_install_case unrelated-collision
mkdir -p "$INSTALL_PREFIX/bin"
printf 'unrelated launcher\n' > "$INSTALL_PREFIX/bin/ssh-yk"
collision_digest=$(file_digest "$INSTALL_PREFIX/bin/ssh-yk")
run_capture "$REPO_ROOT/install.sh" --prefix "$INSTALL_PREFIX"
assert_failure "unrelated public launcher collision fails"
assert_contains "$TEST_STDERR" "refusing to replace unrecognized file" "launcher collision is actionable"
assert_eq "$collision_digest" "$(file_digest "$INSTALL_PREFIX/bin/ssh-yk")" "unrelated launcher is untouched"
assert_file_absent "$INSTALL_PREFIX/libexec/ssh-yubikit"
assert_file_absent "$INSTALL_PREFIX/bin/yk-detect"

setup_install_case corrupt-runtime-marker
run_capture "$REPO_ROOT/install.sh" --prefix "$INSTALL_PREFIX"
assert_status 0 "fixture install succeeds"
printf 'not the ownership marker\n' > "$INSTALL_PREFIX/libexec/ssh-yubikit/.ssh-yubikit-owned"
launcher_digest=$(file_digest "$INSTALL_PREFIX/bin/ssh-yk")
run_capture "$REPO_ROOT/install.sh" --prefix "$INSTALL_PREFIX"
assert_failure "corrupt runtime marker prevents upgrade"
assert_contains "$TEST_STDERR" "refusing to replace unrecognized private runtime" "bad marker is actionable"
assert_eq "$launcher_digest" "$(file_digest "$INSTALL_PREFIX/bin/ssh-yk")" "upgrade preflight precedes launcher mutation"

setup_install_case traversal-prefix
run_capture "$REPO_ROOT/install.sh" --prefix "$TEST_CASE_DIR/safe/../escape"
assert_status 64 "parent path component in prefix is rejected"
assert_file_absent "$TEST_CASE_DIR/escape"
run_capture "$REPO_ROOT/install.sh" --prefix "$TEST_CASE_DIR/safe/./escape"
assert_status 64 "dot path component in prefix is rejected"
run_capture "$REPO_ROOT/install.sh" --prefix /usr/local --destdir "$TEST_CASE_DIR/stage/../escape"
assert_status 64 "parent path component in destdir is rejected"

setup_install_case uninstall
run_capture "$REPO_ROOT/install.sh" --prefix "$INSTALL_PREFIX"
assert_status 0 "fixture install succeeds"
printf 'keep me\n' > "$INSTALL_PREFIX/bin/unrelated"
run_capture "$REPO_ROOT/install.sh" --uninstall --prefix "$INSTALL_PREFIX"
assert_status 0 "managed uninstall succeeds"
for command_name in "${commands[@]}"; do
    assert_file_absent "$INSTALL_PREFIX/bin/$command_name"
done
assert_file_absent "$INSTALL_PREFIX/libexec/ssh-yubikit"
assert_dir_exists "$INSTALL_PREFIX/bin"
assert_dir_exists "$INSTALL_PREFIX/libexec"
assert_file_content "keep me" "$INSTALL_PREFIX/bin/unrelated"
assert_state_sentinels_unchanged

setup_install_case partial-uninstall
run_capture "$REPO_ROOT/install.sh" --prefix "$INSTALL_PREFIX"
assert_status 0 "fixture install succeeds"
rm -- "$INSTALL_PREFIX/bin/yk-list"
run_capture "$REPO_ROOT/install.sh" --uninstall --prefix "$INSTALL_PREFIX"
assert_status 0 "uninstall accepts a missing managed launcher"
assert_file_absent "$INSTALL_PREFIX/libexec/ssh-yubikit"

setup_install_case unsafe-uninstall
run_capture "$REPO_ROOT/install.sh" --prefix "$INSTALL_PREFIX"
assert_status 0 "fixture install succeeds"
printf 'user replacement\n' > "$INSTALL_PREFIX/bin/yk-list"
managed_digest=$(file_digest "$INSTALL_PREFIX/bin/ssh-yk")
run_capture "$REPO_ROOT/install.sh" --uninstall --prefix "$INSTALL_PREFIX"
assert_failure "uninstall refuses an unrecognized expected launcher"
assert_contains "$TEST_STDERR" "refusing to replace unrecognized file" "unsafe uninstall refusal is clear"
assert_eq "$managed_digest" "$(file_digest "$INSTALL_PREFIX/bin/ssh-yk")" "uninstall preflight prevents partial removal"
assert_dir_exists "$INSTALL_PREFIX/libexec/ssh-yubikit"
assert_state_sentinels_unchanged

run_capture "$REPO_ROOT/bin/yk-detect" --help
assert_status 0 "source-checkout commands still run after installer tests"
assert_contains "$TEST_STDOUT" "Usage: yk-detect" "source command output is intact"

test_done

#!/usr/bin/env bash
set -euo pipefail

TEST_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/test-common.sh
source "$TEST_DIR/lib/test-common.sh"

test_init
test_case detect

detect="$REPO_ROOT/bin/yk-detect"

write_mock ykman <<'EOF'
[[ "${1:-}" == "list" && "${2:-}" == "--serials" ]]
case "${YKMAN_TEST_MODE:-zero}" in
    zero) ;;
    one) printf '11111111\n' ;;
    multiple) printf '11111111\n\n22222222\n' ;;
    malformed-one) printf 'not-a-serial value\n' ;;
    malformed-multiple) printf 'not-a-serial\n  strange value  \n' ;;
    failure) exit 9 ;;
esac
EOF

no_ykman="$TEST_CASE_DIR/no-ykman"
mkdir -p "$no_ykman"
ln -s "$(command -v bash)" "$no_ykman/bash"
ln -s "$(command -v dirname)" "$no_ykman/dirname"
ln -s "$(command -v sed)" "$no_ykman/sed"

run_capture env PATH="$no_ykman" "$detect"
assert_status 2 "missing ykman should return 2"
assert_contains "$TEST_STDERR" 'ykman not found'

run_capture env YKMAN_TEST_MODE=zero "$detect"
assert_status 1 "zero devices should return 1"
assert_contains "$TEST_STDERR" 'no YubiKey detected'

run_capture env YKMAN_TEST_MODE=one "$detect"
assert_success
assert_eq '11111111' "$TEST_STDOUT" "one serial should be printed"

run_capture env YKMAN_TEST_MODE=multiple "$detect"
assert_success
assert_eq $'11111111\n22222222' "$TEST_STDOUT" "multiple serials should be printed"

run_capture env YKMAN_TEST_MODE=one "$detect" --one
assert_success
assert_eq '11111111' "$TEST_STDOUT" "--one should accept one serial"

run_capture env YKMAN_TEST_MODE=zero "$detect" --one
assert_status 1 "--one with zero devices should fail"

run_capture env YKMAN_TEST_MODE=multiple "$detect" --one
assert_status 3 "--one with multiple devices should return 3"
assert_contains "$TEST_STDERR" 'expected exactly one YubiKey, found 2'

run_capture env YKMAN_TEST_MODE=malformed-one "$detect"
assert_success "current discovery passes through a single nonblank ykman line"
assert_eq 'not-a-serial value' "$TEST_STDOUT" "malformed single line should be passed through"

run_capture env YKMAN_TEST_MODE=malformed-multiple "$detect" --one
assert_status 3 "two malformed nonblank lines still count as two devices"

run_capture env YKMAN_TEST_MODE=failure "$detect"
assert_status 1 "current ykman command failure appears as no detected devices"
assert_contains "$TEST_STDERR" 'no YubiKey detected' "ykman failure behavior remains characterized"

run_capture "$detect" --unexpected
assert_status 64 "unknown arguments should return 64"

detect_source="$(< "$detect")"
assert_not_contains "$detect_source" 'ssh-add' "hardware discovery must not contain agent policy"
assert_not_contains "$detect_source" 'registry.sh' "hardware discovery must not parse registry state"
assert_not_contains "$detect_source" 'ForwardAgent' "hardware discovery must not contain forwarding policy"

test_done

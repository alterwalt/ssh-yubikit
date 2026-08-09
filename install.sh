#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"

COMMANDS=(
    ssh-yk
    yk-agent-ensure
    yk-detect
    yk-enroll
    yk-list
    yk-register
)

LIBRARIES=(
    common.sh
    registry.sh
)

RUNTIME_MARKER_CONTENT="ssh-yubikit-private-runtime-v1"
LAUNCHER_MARKER="# ssh-yubikit-managed-launcher"

usage() {
    cat <<'EOF'
Usage: ./install.sh [options]

Install or uninstall ssh-yubikit program files.

Options:
  --prefix PATH    Installation prefix. Default: $PREFIX or $HOME/.local
  --destdir PATH   Staging root prepended to the prefix. Default: $DESTDIR
  --uninstall      Remove managed ssh-yubikit program files.
  -h, --help       Show this help.

The installer never removes ssh-yubikit configuration, registry data,
OpenSSH credential files, public keys, SSH configuration, or agent state.
EOF
}

usage_error() {
    printf 'ERROR: %s\n' "$*" >&2
    usage >&2
    exit 64
}

die() {
    printf 'ERROR: %s\n' "$*" >&2
    exit 1
}

warn() {
    printf 'WARN: %s\n' "$*" >&2
}

require_cmd() {
    local command_name="${1:-}"

    [[ -n "$command_name" ]] || die "missing command name"
    command -v "$command_name" >/dev/null 2>&1 || die "$command_name not found"
}

path_exists() {
    local path="${1:-}"

    [[ -e "$path" || -L "$path" ]]
}

validate_path_argument() {
    local name="${1:-path}"
    local value="${2:-}"

    [[ -n "$value" ]] || usage_error "$name must not be empty"

    case "$value" in
        *$'\t'*|*$'\n'*|*$'\r'*)
            usage_error "$name must not contain tabs or newlines"
            ;;
    esac

    [[ "$value" == /* ]] || usage_error "$name must be absolute: $value"

    case "$value" in
        */./*|*/../*|*/.|*/..)
            usage_error "$name must not contain . or .. path components: $value"
            ;;
    esac
}

trim_trailing_slashes() {
    local value="${1:-}"

    while [[ "$value" != "/" && "$value" == */ ]]; do
        value="${value%/}"
    done

    printf '%s\n' "$value"
}

launcher_is_managed() {
    local launcher="${1:-}"
    local first_line=""

    [[ -f "$launcher" && ! -L "$launcher" ]] || return 1
    IFS= read -r first_line < "$launcher" || return 1
    [[ "$first_line" == "#!/usr/bin/env bash" ]] || return 1

    grep -Fxq -- "$LAUNCHER_MARKER" "$launcher" || return 1
    grep -Fxq -- 'command_name="${0##*/}"' "$launcher" || return 1
    grep -Fxq -- 'target="$launcher_dir/../libexec/ssh-yubikit/bin/$command_name"' "$launcher" || return 1
    grep -Fxq -- 'exec "$target" "$@"' "$launcher" || return 1
}

runtime_is_managed() {
    local runtime="${1:-}"
    local marker="$runtime/.ssh-yubikit-owned"
    local -a marker_lines=()

    [[ -d "$runtime" && ! -L "$runtime" ]] || return 1
    [[ -f "$marker" && ! -L "$marker" ]] || return 1
    mapfile -t marker_lines < "$marker"
    [[ "${#marker_lines[@]}" -eq 1 && "${marker_lines[0]}" == "$RUNTIME_MARKER_CONTENT" ]]
}

path_is_on_path() {
    local wanted="${1:-}"
    local component
    local -a path_components=()

    IFS=: read -r -a path_components <<< "${PATH:-}"
    for component in "${path_components[@]}"; do
        if [[ "$component" == "$wanted" ]]; then
            return 0
        fi
    done

    return 1
}

prefix="${PREFIX:-}"
destdir="${DESTDIR:-}"
action="install"
action_set=0

if [[ -z "$prefix" && -n "${HOME:-}" ]]; then
    prefix="$HOME/.local"
fi

while [[ "$#" -gt 0 ]]; do
    case "$1" in
        --prefix)
            [[ "$#" -ge 2 && -n "$2" ]] || usage_error "--prefix requires a value"
            prefix="$2"
            shift 2
            ;;
        --destdir)
            [[ "$#" -ge 2 && -n "$2" ]] || usage_error "--destdir requires a value"
            destdir="$2"
            shift 2
            ;;
        --uninstall)
            [[ "$action_set" -eq 0 ]] || usage_error "--uninstall specified more than once"
            action="uninstall"
            action_set=1
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            usage_error "unknown argument: $1"
            ;;
    esac
done

validate_path_argument "prefix" "$prefix"
prefix="$(trim_trailing_slashes "$prefix")"

if [[ -n "$destdir" ]]; then
    validate_path_argument "destdir" "$destdir"
    destdir="$(trim_trailing_slashes "$destdir")"
fi

if [[ -z "$destdir" ]]; then
    install_prefix="$prefix"
elif [[ "$prefix" == "/" ]]; then
    install_prefix="$destdir"
else
    install_prefix="${destdir%/}$prefix"
fi

public_bin="$install_prefix/bin"
runtime_parent="$install_prefix/libexec"
runtime_root="$runtime_parent/ssh-yubikit"
launcher_source="$SCRIPT_DIR/install/launcher.sh"

require_cmd grep
require_cmd rm

preflight_destinations() {
    local command_name launcher

    if path_exists "$public_bin" && [[ ! -d "$public_bin" ]]; then
        die "public command directory path is not a directory: $public_bin"
    fi

    if path_exists "$runtime_parent" && [[ ! -d "$runtime_parent" ]]; then
        die "private runtime parent path is not a directory: $runtime_parent"
    fi

    for command_name in "${COMMANDS[@]}"; do
        launcher="$public_bin/$command_name"
        if path_exists "$launcher" && ! launcher_is_managed "$launcher"; then
            die "refusing to replace unrecognized file: $launcher"
        fi
    done

    if path_exists "$runtime_root" && ! runtime_is_managed "$runtime_root"; then
        die "refusing to replace unrecognized private runtime: $runtime_root"
    fi
}

validate_source_inventory() {
    local command_name library

    [[ -f "$launcher_source" && -r "$launcher_source" ]] || die "launcher template not found: $launcher_source"
    launcher_is_managed "$launcher_source" || die "launcher template is not recognized as managed: $launcher_source"

    for command_name in "${COMMANDS[@]}"; do
        if [[ ! -f "$SCRIPT_DIR/bin/$command_name" || ! -r "$SCRIPT_DIR/bin/$command_name" || ! -x "$SCRIPT_DIR/bin/$command_name" ]]; then
            die "runtime command is missing or unusable: $SCRIPT_DIR/bin/$command_name"
        fi
    done

    for library in "${LIBRARIES[@]}"; do
        if [[ ! -f "$SCRIPT_DIR/lib/$library" || ! -r "$SCRIPT_DIR/lib/$library" ]]; then
            die "runtime library is missing or unreadable: $SCRIPT_DIR/lib/$library"
        fi
    done
}

do_uninstall() {
    local command_name launcher

    preflight_destinations

    for command_name in "${COMMANDS[@]}"; do
        launcher="$public_bin/$command_name"
        if path_exists "$launcher"; then
            rm -f -- "$launcher" || die "failed to remove managed launcher: $launcher"
        fi
    done

    if path_exists "$runtime_root"; then
        runtime_is_managed "$runtime_root" || die "refusing to remove unrecognized private runtime: $runtime_root"
        rm -rf -- "$runtime_root" || die "failed to remove managed private runtime: $runtime_root"
    fi

    printf 'ssh-yubikit program files removed from: %s\n' "$install_prefix"
    printf 'Persistent registry, credential, SSH configuration, and agent state were not removed.\n'
}

runtime_stage=""
launcher_stage=""
backup_parent=""
old_runtime_moved=0
new_runtime_published=0
launcher_publish_started=0
install_finished=0

cleanup_install() {
    local status="$?"
    local backup_runtime=""

    trap - EXIT HUP INT TERM
    set +e

    if [[ -n "$backup_parent" ]]; then
        backup_runtime="$backup_parent/runtime"
    fi

    if [[ "$status" -ne 0 && "$old_runtime_moved" -eq 1 ]]; then
        if [[ "$new_runtime_published" -eq 1 ]] && runtime_is_managed "$runtime_root"; then
            rm -rf -- "$runtime_root"
        fi

        if ! path_exists "$runtime_root" && [[ -d "$backup_runtime" ]]; then
            if mv -- "$backup_runtime" "$runtime_root"; then
                warn "restored previous private runtime after installation failure"
            else
                warn "could not restore previous private runtime; preserved backup at: $backup_runtime"
            fi
        fi
    elif [[ "$status" -ne 0 && "$new_runtime_published" -eq 1 && "$launcher_publish_started" -eq 0 ]]; then
        if runtime_is_managed "$runtime_root"; then
            rm -rf -- "$runtime_root"
        fi
    fi

    if [[ -n "$runtime_stage" && -d "$runtime_stage" ]]; then
        rm -rf -- "$runtime_stage"
    fi

    if [[ -n "$launcher_stage" && -d "$launcher_stage" ]]; then
        rm -rf -- "$launcher_stage"
    fi

    if [[ -n "$backup_parent" && -d "$backup_parent" ]]; then
        if [[ ! -e "$backup_parent/runtime" ]]; then
            rm -rf -- "$backup_parent"
        elif [[ "$install_finished" -eq 1 ]]; then
            rm -rf -- "$backup_parent"
        else
            warn "previous private runtime backup retained at: $backup_parent/runtime"
        fi
    fi

    exit "$status"
}

do_install() {
    local command_name library backup_runtime
    local public_bin_existed=0
    local runtime_parent_existed=0

    require_cmd install
    require_cmd chmod
    require_cmd mkdir
    require_cmd mktemp
    require_cmd mv
    require_cmd rmdir

    validate_source_inventory
    preflight_destinations

    path_exists "$public_bin" && public_bin_existed=1
    path_exists "$runtime_parent" && runtime_parent_existed=1

    trap cleanup_install EXIT
    trap 'exit 129' HUP
    trap 'exit 130' INT
    trap 'exit 143' TERM

    mkdir -p -- "$public_bin" "$runtime_parent"

    if [[ "$public_bin_existed" -eq 0 ]]; then
        chmod 755 "$public_bin"
    fi

    if [[ "$runtime_parent_existed" -eq 0 ]]; then
        chmod 755 "$runtime_parent"
    fi

    runtime_stage="$(mktemp -d "$runtime_parent/.ssh-yubikit.new.XXXXXX")"
    launcher_stage="$(mktemp -d "$public_bin/.ssh-yubikit.launchers.XXXXXX")"

    mkdir -p -- "$runtime_stage/bin" "$runtime_stage/lib"
    chmod 755 "$runtime_stage" "$runtime_stage/bin" "$runtime_stage/lib" "$launcher_stage"

    for command_name in "${COMMANDS[@]}"; do
        install -m 755 "$SCRIPT_DIR/bin/$command_name" "$runtime_stage/bin/$command_name"
        install -m 755 "$launcher_source" "$launcher_stage/$command_name"
    done

    for library in "${LIBRARIES[@]}"; do
        install -m 644 "$SCRIPT_DIR/lib/$library" "$runtime_stage/lib/$library"
    done

    printf '%s\n' "$RUNTIME_MARKER_CONTENT" > "$runtime_stage/.ssh-yubikit-owned"
    chmod 644 "$runtime_stage/.ssh-yubikit-owned"

    if path_exists "$runtime_root"; then
        backup_parent="$(mktemp -d "$runtime_parent/.ssh-yubikit.backup.XXXXXX")"
        backup_runtime="$backup_parent/runtime"

        old_runtime_moved=1
        if ! mv -- "$runtime_root" "$backup_runtime"; then
            old_runtime_moved=0
            die "failed to preserve existing private runtime before upgrade"
        fi
    fi

    new_runtime_published=1
    if ! mv -- "$runtime_stage" "$runtime_root"; then
        die "failed to publish new private runtime: $runtime_root"
    fi
    runtime_stage=""

    launcher_publish_started=1
    for command_name in "${COMMANDS[@]}"; do
        if ! mv -- "$launcher_stage/$command_name" "$public_bin/$command_name"; then
            die "failed to publish managed launcher: $public_bin/$command_name"
        fi
    done

    rmdir -- "$launcher_stage" || die "failed to remove launcher staging directory: $launcher_stage"
    launcher_stage=""

    install_finished=1

    printf 'ssh-yubikit installed successfully.\n'
    printf '  commands: %s\n' "$public_bin"
    printf '  runtime:  %s\n' "$runtime_root"

    if [[ -z "$destdir" ]] && ! path_is_on_path "$prefix/bin"; then
        warn "installation succeeded, but $prefix/bin is not on PATH"
        printf 'Add it manually, for example:\n' >&2
        printf '  export PATH=%q:"$PATH"\n' "$prefix/bin" >&2
    fi
}

if [[ "$action" == "uninstall" ]]; then
    do_uninstall
else
    do_install
fi

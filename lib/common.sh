#!/usr/bin/env bash

# Common helpers for ssh-yubikit.
#
# This file should stay boring:
# - paths
# - errors
# - dependency checks
# - safe string/path helpers
#
# It should not contain YubiKey, registry, ssh-agent, or host logic.

yubikit_config_home() {
    printf '%s\n' "${YUBIKIT_CONFIG_HOME:-${XDG_CONFIG_HOME:-$HOME/.config}/ssh-yubikit}"
}

yubikit_registry_path() {
    printf '%s\n' "${YUBIKIT_REGISTRY:-$(yubikit_config_home)/key-registry.tsv}"
}

yubikit_ssh_dir() {
    printf '%s\n' "${YUBIKIT_SSH_DIR:-$HOME/.ssh}"
}

yubikit_expand_path() {
    case "${1:-}" in
        "~")
            printf '%s\n' "$HOME"
            ;;
        "~/"*)
            printf '%s/%s\n' "$HOME" "${1#"~/"}"
            ;;
        *)
            printf '%s\n' "${1:-}"
            ;;
    esac
}

yubikit_die() {
    printf 'ERROR: %s\n' "$*" >&2
    exit 1
}

yubikit_warn() {
    printf 'WARN: %s\n' "$*" >&2
}

yubikit_info() {
    printf 'INFO: %s\n' "$*" >&2
}

yubikit_require_cmd() {
    local cmd="${1:-}"

    [[ -n "$cmd" ]] || yubikit_die "missing command name"

    command -v "$cmd" >/dev/null 2>&1 || yubikit_die "$cmd not found"
}

yubikit_ensure_dir() {
    local dir="${1:-}"
    local mode="${2:-700}"

    [[ -n "$dir" ]] || yubikit_die "missing directory path"

    mkdir -p "$dir"
    chmod "$mode" "$dir"
}

yubikit_safe_label() {
    local label="${1:-}"

    [[ -n "$label" ]] || yubikit_die "missing label"

    label="${label// /_}"
    label="$(printf '%s' "$label" | tr -c 'A-Za-z0-9_-' '_')"

    # Trim leading/trailing underscores produced by normalization.
    label="${label##_}"
    label="${label%%_}"

    [[ -n "$label" ]] || yubikit_die "label normalized to empty string"

    printf '%s\n' "$label"
}

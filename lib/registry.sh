#!/usr/bin/env bash

# Registry helpers for ssh-yubikit.
#
# Registry format:
#
#   serial<TAB>label<TAB>keyfile<TAB>pubfile<TAB>type<TAB>comment
#
# Default path:
#
#   ~/.config/ssh-yubikit/key-registry.tsv
#
# This file should only contain registry/table logic.
# It should not call ykman, ssh-keygen, ssh-add, or ssh.

# shellcheck source=common.sh
source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/common.sh"

YUBIKIT_REGISTRY_HEADER=$'serial\tlabel\tkeyfile\tpubfile\ttype\tcomment'

yubikit_registry_validate_field() {
    local name="${1:-field}"
    local value="${2:-}"
    local required="${3:-1}"

    if [[ "$required" -eq 1 && -z "$value" ]]; then
        yubikit_die "missing registry $name"
    fi

    case "$value" in
        *$'\t'*|*$'\n'*|*$'\r'*)
            yubikit_die "registry $name contains a tab or newline"
            ;;
    esac
}

yubikit_registry_init() {
    local registry
    registry="$(yubikit_registry_path)"

    yubikit_ensure_dir "$(dirname "$registry")" 700

    if [[ ! -f "$registry" ]]; then
        printf '%s\n' "$YUBIKIT_REGISTRY_HEADER" > "$registry"
        chmod 600 "$registry"
        return 0
    fi

    yubikit_registry_validate_header
}

yubikit_registry_require() {
    local registry
    registry="$(yubikit_registry_path)"

    [[ -f "$registry" ]] || yubikit_die "registry not found: $registry"

    yubikit_registry_validate_header
}

yubikit_registry_validate_header() {
    local registry header
    registry="$(yubikit_registry_path)"

    [[ -f "$registry" ]] || yubikit_die "registry not found: $registry"

    IFS= read -r header < "$registry" || yubikit_die "registry is empty: $registry"

    if [[ "$header" != "$YUBIKIT_REGISTRY_HEADER" ]]; then
        yubikit_die "invalid registry header in $registry"
    fi
}

yubikit_registry_find_by_serial() {
    local serial="${1:-}"
    local registry

    [[ -n "$serial" ]] || yubikit_die "missing serial"

    registry="$(yubikit_registry_path)"
    yubikit_registry_require

    awk -F '\t' -v serial="$serial" '
        NR == 1 { next }
        $1 == serial { print }
    ' "$registry"
}

yubikit_registry_find_by_label() {
    local label="${1:-}"
    local registry

    [[ -n "$label" ]] || yubikit_die "missing label"

    registry="$(yubikit_registry_path)"
    yubikit_registry_require

    awk -F '\t' -v label="$label" '
        NR == 1 { next }
        $2 == label { print }
    ' "$registry"
}

yubikit_registry_has_serial() {
    local serial="${1:-}"

    [[ -n "$serial" ]] || yubikit_die "missing serial"

    [[ -n "$(yubikit_registry_find_by_serial "$serial")" ]]
}

yubikit_registry_has_label() {
    local label="${1:-}"

    [[ -n "$label" ]] || yubikit_die "missing label"

    [[ -n "$(yubikit_registry_find_by_label "$label")" ]]
}

yubikit_registry_upsert() {
    local serial="${1:-}"
    local label="${2:-}"
    local keyfile="${3:-}"
    local pubfile="${4:-}"
    local type="${5:-ed25519-sk}"
    local comment="${6:-}"
    local registry tmp

    [[ -n "$serial" ]] || yubikit_die "missing serial"
    [[ -n "$label" ]] || yubikit_die "missing label"
    [[ -n "$keyfile" ]] || yubikit_die "missing keyfile"
    [[ -n "$pubfile" ]] || yubikit_die "missing pubfile"
    [[ -n "$type" ]] || yubikit_die "missing type"

    registry="$(yubikit_registry_path)"

    yubikit_registry_init

    tmp="$(mktemp "${registry}.tmp.XXXXXX")"

    awk -F '\t' -v OFS='\t' \
        -v serial="$serial" \
        -v label="$label" \
        -v keyfile="$keyfile" \
        -v pubfile="$pubfile" \
        -v type="$type" \
        -v comment="$comment" '
        NR == 1 {
            print
            next
        }

        $1 == serial || $2 == label {
            if (!updated) {
                print serial, label, keyfile, pubfile, type, comment
                updated = 1
            }
            next
        }

        {
            print
        }

        END {
            if (!updated) {
                print serial, label, keyfile, pubfile, type, comment
            }
        }
    ' "$registry" > "$tmp"

    mv "$tmp" "$registry"
    chmod 600 "$registry"
}

yubikit_registry_insert() {
    local serial="${1:-}"
    local label="${2:-}"
    local keyfile="${3:-}"
    local pubfile="${4:-}"
    local type="${5:-}"
    local comment="${6:-}"
    local registry tmp status

    yubikit_registry_validate_field "serial" "$serial"
    yubikit_registry_validate_field "label" "$label"
    yubikit_registry_validate_field "keyfile" "$keyfile"
    yubikit_registry_validate_field "pubfile" "$pubfile"
    yubikit_registry_validate_field "type" "$type"
    yubikit_registry_validate_field "comment" "$comment" 0

    registry="$(yubikit_registry_path)"

    yubikit_registry_init

    tmp="$(mktemp "${registry}.tmp.XXXXXX")"

    if YUBIKIT_INSERT_SERIAL="$serial" \
        YUBIKIT_INSERT_LABEL="$label" \
        awk -F '\t' '
        BEGIN {
            serial = ENVIRON["YUBIKIT_INSERT_SERIAL"]
            label = ENVIRON["YUBIKIT_INSERT_LABEL"]
        }

        NR == 1 {
            print
            next
        }

        $1 == serial {
            serial_conflict = 1
        }

        $2 == label {
            label_conflict = 1
        }

        {
            print
        }

        END {
            if (serial_conflict) {
                exit 20
            }
            if (label_conflict) {
                exit 21
            }
        }
    ' "$registry" > "$tmp"; then
        :
    else
        status="$?"
        rm -f -- "$tmp"

        case "$status" in
            20) yubikit_die "YubiKey serial already registered: $serial" ;;
            21) yubikit_die "registry label already exists: $label" ;;
            *) yubikit_die "failed to write registry: $registry" ;;
        esac
    fi

    if ! printf '%s\t%s\t%s\t%s\t%s\t%s\n' \
        "$serial" "$label" "$keyfile" "$pubfile" "$type" "$comment" >> "$tmp"; then
        rm -f -- "$tmp"
        yubikit_die "failed to write registry: $registry"
    fi

    if ! mv -- "$tmp" "$registry"; then
        rm -f -- "$tmp"
        yubikit_die "failed to replace registry: $registry"
    fi

    chmod 600 "$registry"
}

yubikit_registry_print_rows() {
    local registry
    registry="$(yubikit_registry_path)"

    yubikit_registry_require

    awk -F '\t' '
        NR == 1 { next }
        NF == 0 { next }
        /^[[:space:]]*#/ { next }
        { print }
    ' "$registry"
}

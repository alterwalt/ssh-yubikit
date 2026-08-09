#!/usr/bin/env bash
set -euo pipefail

# ssh-yubikit-managed-launcher

launcher_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
command_name="${0##*/}"
target="$launcher_dir/../libexec/ssh-yubikit/bin/$command_name"

if [[ ! -x "$target" ]]; then
    printf 'ERROR: ssh-yubikit command not found or not executable: %s\n' "$target" >&2
    exit 1
fi

exec "$target" "$@"

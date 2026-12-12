#!/usr/bin/env bash
# Run as root on the target. Read exactly one operator public key from stdin.
set -euo pipefail
alias_name=${1:?Usage: prepare-target.sh INVENTORY_ALIAS < login-key.pub}
[[ $EUID == 0 && $alias_name =~ ^[a-zA-Z0-9][a-zA-Z0-9.-]*$ ]] || {
    echo '以 root 在目标机运行，并指定有效的清单别名。' >&2
    exit 1
}
command -v python3 >/dev/null || { echo '请先安装 python3' >&2; exit 1; }
host_key=/etc/ssh/ssh_host_ed25519_key.pub
ssh-keygen -lf "$host_key" >&2
read -r key_type key_body _
[[ $key_type == ssh-ed25519 && -n $key_body ]] || exit 1
login_key="$key_type $key_body"
ssh-keygen -lf /dev/stdin <<< "$login_key" >&2
if ! id awxops >/dev/null 2>&1; then
    useradd --create-home --shell /bin/bash awxops
fi
# Write as the account owner, including when a pre-existing account owns the directory.
runuser -u awxops -- bash -c '
    set -eu
    cd "$HOME"
    umask 077
    mkdir -p .ssh
    chmod 700 .ssh
    touch .ssh/authorized_keys
    chmod 600 .ssh/authorized_keys
    if ! grep -Fq -- "$1" .ssh/authorized_keys; then
        printf "\n%s\n" "$1" >> .ssh/authorized_keys
    fi
' _ "$login_key"
if command -v restorecon >/dev/null; then
    restorecon -R "$(getent passwd awxops | cut -d: -f6)/.ssh"
fi
awk -v alias_name="$alias_name" '{print alias_name, $1, $2}' "$host_key"

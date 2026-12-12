#!/usr/bin/env bash
# Optional local enrollment, only for hosts where authorized_keys is locally managed.
set -euo pipefail
alias_name=${1:?Usage: prepare-target.sh INVENTORY_ALIAS < login-key.pub}
[[ $EUID != 0 && $(id -un) == ansible && $alias_name =~ ^[a-zA-Z0-9][a-zA-Z0-9.-]*$ ]] || {
    echo '请以已批准的非特权 ansible 身份执行，指定有效的清单别名。' >&2
    exit 1
}
command -v python3 >/dev/null || { echo '请先准备 python3' >&2; exit 1; }
host_key=/etc/ssh/ssh_host_ed25519_key.pub
ssh-keygen -lf "$host_key" >&2
read -r key_type key_body _
[[ $key_type == ssh-ed25519 && -n $key_body ]] || exit 1
login_key="$key_type $key_body"
ssh-keygen -lf /dev/stdin <<< "$login_key" >&2
cd "$HOME"
umask 077
mkdir -p .ssh
chmod 700 .ssh
touch .ssh/authorized_keys
chmod 600 .ssh/authorized_keys
if ! grep -Fq -- "$login_key" .ssh/authorized_keys; then
    printf '\nrestrict %s\n' "$login_key" >> .ssh/authorized_keys
fi
awk -v alias_name="$alias_name" '{print alias_name, $1, $2}' "$host_key"

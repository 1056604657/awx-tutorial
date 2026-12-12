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
echo '服务器公钥指纹：' >&2
ssh-keygen -lf "$host_key" >&2
read -r -p '粘贴 AWX 的登录公钥整行：' key_type key_body third _
if [[ $key_type == restrict ]]; then
    key_type=$key_body
    key_body=$third
fi
[[ $key_type == ssh-ed25519 && $key_body =~ ^[A-Za-z0-9+/]{68}$ ]] || {
    echo '请输入 ssh-ed25519 或 restrict ssh-ed25519 开头的登录公钥。' >&2
    exit 1
}
[[ $key_body != "$(awk '{print $2}' "$host_key")" ]] || {
    echo '粘贴的是本机的主机公钥，请改用 AWX 登录公钥。' >&2
    exit 1
}
login_key="$key_type $key_body"
echo 'AWX 登录公钥指纹：' >&2
ssh-keygen -lf /dev/stdin <<< "$login_key" >&2
cd "$HOME"
umask 077
mkdir -p .ssh
chmod 700 .ssh
touch .ssh/authorized_keys
chmod 600 .ssh/authorized_keys
status=$(awk -v key="$key_body" '
    /^[[:space:]]*#/ {next}
    {for (i=1; i<NF; i++) if ($i=="ssh-ed25519" && $(i+1)==key) {
        if (i==2 && $1=="restrict") found=1
        else other=1
    }}
    END {print other ? "review" : (found ? "present" : "new")}
' .ssh/authorized_keys)
case "$status" in
    new) printf '\nrestrict %s\n' "$login_key" >> .ssh/authorized_keys ;;
    present) echo '同一把受限公钥已登记，未重复添加。' >&2 ;;
    *) echo '同一把公钥已有其他授权选项，请先人工复核，未添加。' >&2; exit 1 ;;
esac
awk -v alias_name="$alias_name" '{print alias_name, $1, $2}' "$host_key"

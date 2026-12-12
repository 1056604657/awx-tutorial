#!/bin/sh
# One-time Linux account enrollment. Run only after approval, via the dedicated
# bootstrap task or at the machine console. Never pass a private key.
set -eu
PATH=/usr/sbin:/usr/bin:/sbin:/bin
export PATH
fail() { printf '%s\n' "$1" >&2; exit 1; }
[ "$(id -u)" -eq 0 ] || fail '只有经授权的本机管理员可以创建账号。'
[ "$#" -eq 1 ] || fail '需要一个 Ed25519 公钥的 Base64 字段。'
case "$1" in ''|*[!A-Za-z0-9+/]*) fail '公钥格式错误。' ;; esac
[ "${#1}" -eq 68 ] || fail '只支持 Ed25519 公钥。'
for tool in ssh-keygen getent useradd runuser; do
    command -v "$tool" >/dev/null || fail "缺少 $tool"
done
printf 'ssh-ed25519 %s\n' "$1" | ssh-keygen -lf - >/dev/null || fail '公钥校验失败。'
if [ -r /etc/ssh/ssh_host_ed25519_key.pub ]; then
    [ "$(awk '{print $2}' /etc/ssh/ssh_host_ed25519_key.pub)" != "$1" ] || fail '不能将本机的主机公钥用作登录公钥。'
fi
key="restrict ssh-ed25519 $1 awx-automation"
# Never take over an existing directory or change an existing user's keys.
if getent passwd ansible >/dev/null; then
    [ "$(id -u ansible)" -ne 0 ] || fail '拒绝 UID 0。'
    [ "$(getent passwd ansible | cut -d: -f6)" = /home/ansible ] || fail '已有账号需人工核对。'
    runuser -u ansible -- awk -v body="$1" '
        $1=="restrict" && $2=="ssh-ed25519" && $3==body {found=1}
        END {exit !found}
    ' /home/ansible/.ssh/authorized_keys ||
        fail '已有 ansible 账号，公钥未匹配。请由账号管理员核对，未修改。'
    echo AWX_ACCOUNT_PRESENT
    exit 0
fi
[ ! -e /home/ansible ] && [ ! -L /home/ansible ] || fail '已有同名家目录，停止。'
# useradd defaults to a locked password. No sudoers, administrative groups or
# global SSH policy are configured here.
useradd -m -U -d /home/ansible -s /bin/bash -c 'AWX automation' ansible
runuser -u ansible -- sh -eu -c '
    umask 077
    cd /home/ansible
    mkdir -p .ssh
    chmod 700 .ssh
    set -C
    printf "%s\n" "$1" > .ssh/authorized_keys
' sh "$key"
if command -v restorecon >/dev/null; then
    restorecon -R /home/ansible/.ssh
fi
echo AWX_ACCOUNT_CREATED

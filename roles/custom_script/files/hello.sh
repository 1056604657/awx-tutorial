#!/bin/sh
set -eu
# 第一次只验证选中了哪台机器、以谁的身份执行。不要打印环境变量和密钥。
# 新脚本从此文件复制，单独命名并经过 MR 评审，失败时返回非零退出码。
printf 'hello host=%s user=%s\n' "$(uname -n)" "$(id -un)"

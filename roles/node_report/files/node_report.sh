#!/bin/sh
set -eu
printf 'host=%s\n' "$(uname -n)"
printf 'kernel=%s\n' "$(uname -r)"
printf 'user=%s\n' "$(id -un)"
df -Pk /

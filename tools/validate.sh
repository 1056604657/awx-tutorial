#!/bin/sh
set -eu
export ANSIBLE_INVENTORY_ANY_UNPARSED_IS_FAILED=true
./start --help >/dev/null
bash -n tools/prepare-target.sh
test -x tools/cloud_inventory.py
for source in inventory/*/*/*/*.yml inventory/*.yml; do
  [ -f "$source" ] || continue
  ansible-inventory -i "$source" --list >/dev/null
done
for play in playbooks/*.yml; do
  ansible-playbook -i inventory/baidu/demo/stg/manual.yml "$play" --syntax-check
done
# Exercise the pre-connection guard using an isolated, loopback-only pilot.
probe=$(mktemp -d)
trap 'rm -f "$probe/hosts.ini"; rmdir "$probe"' EXIT
printf '[pilot]\nprobe ansible_host=127.0.0.1 ansible_port=1\n' > "$probe/hosts.ini"
for setting in ansible_user=root ansible_ssh_user=root ansible_become=true; do
  if output=$(ansible-playbook -i "$probe/hosts.ini" -e "$setting" playbooks/connectivity.yml 2>&1); then
    echo "Expected identity check to reject $setting" >&2
    exit 1
  fi
  printf '%s\n' "$output" | grep -q '只允许使用 hmkc'
done
for script in roles/*/files/*.sh; do
  sh -n "$script"
done

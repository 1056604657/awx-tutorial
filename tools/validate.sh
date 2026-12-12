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
for script in roles/*/files/*.sh; do
  sh -n "$script"
done

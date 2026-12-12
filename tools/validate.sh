#!/bin/sh
set -eu
export ANSIBLE_INVENTORY_ANY_UNPARSED_IS_FAILED=true
./start --help >/dev/null
python3 - <<'PYTHON'
import re
from pathlib import Path
import yaml
base = Path('roles/custom_script')
names = yaml.safe_load((base / 'scripts.yml').read_text())['reviewed_scripts']
assert 'hello' in names and len(names) == len(set(names))
for name in names:
    assert re.fullmatch('[a-z][a-z0-9_]{0,62}', name), name
    assert (base / 'files' / (name + '.sh')).is_file(), name
PYTHON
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
for setting in ansible_user=root ansible_user=hmkc ansible_user=awxinit ansible_ssh_user=root ansible_become=true; do
  if output=$(ansible-playbook -i "$probe/hosts.ini" -e "$setting" playbooks/connectivity.yml 2>&1); then
    echo "Expected identity check to reject $setting" >&2
    exit 1
  fi
  printf '%s\n' "$output" | grep -q '只允许使用 ansible'
done
expect_rejection() {
  reason=$1
  shift
  if output=$(ansible-playbook -i "$probe/hosts.ini" "$@" 2>&1); then
    echo "Missing guard for $*" >&2
    exit 1
  fi
  printf '%s\n' "$output" | grep -q "$reason" || { echo "$output" >&2; exit 1; }
}
expect_rejection 'Limit 必须' playbooks/run_script.yml
expect_rejection 'Limit 必须' playbooks/initialize.yml --limit all
expect_rejection 'Limit 必须' playbooks/run_script.yml --limit probe,missing
expect_rejection 'Limit 必须' playbooks/run_script.yml --limit probe -e '{"approved_targets":["different"]}'
expect_rejection '已评审' playbooks/run_script.yml --limit probe -e script_id=../other
expect_rejection 'confirm_hosts' playbooks/initialize.yml --limit probe -e init_action=run_script
expect_rejection 'confirm_hosts' playbooks/initialize.yml --limit probe -e init_action=create_account -e confirm_hosts=probe -u ansible
for script in roles/*/files/*.sh; do
  sh -n "$script"
done

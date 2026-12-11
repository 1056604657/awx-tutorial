"""Generate a reviewable inventory for one BCE account and one region."""
import argparse
import ipaddress
import json
import os
import re
import sys
import tempfile
from pathlib import Path

import yaml
from baidubce import protocol
from baidubce.auth.bce_credentials import BceCredentials
from baidubce.bce_client_configuration import BceClientConfiguration
from baidubce.services.bcc.bcc_client import BccClient


def list_instances(client):
    marker = None
    seen = set()
    while True:
        page = client.list_instances(marker=marker, max_keys=100)
        if not isinstance(page.instances, list) or type(page.is_truncated) is not bool:
            raise ValueError("Unexpected BCC pagination response")
        yield from page.instances
        if not page.is_truncated:
            return
        marker = page.next_marker
        if not marker or marker in seen:
            raise ValueError("Missing or repeated pagination marker")
        seen.add(marker)


def inventory(config, instances):
    selected = set(config["pilot_ids"])
    if not selected:
        raise ValueError("pilot_ids must contain enrolled instance IDs")
    hosts = {}
    missing = selected.copy()
    for vm in instances:
        if vm.id not in selected:
            continue
        if vm.id not in missing:
            raise ValueError(f"Duplicate instance {vm.id}")
        missing.remove(vm.id)
        if vm.status != "Running":
            raise ValueError(f"{vm.id} is not Running")
        address = str(ipaddress.IPv4Address(vm.internal_ip))
        alias = "bce-{project}-{environment}-{region}-".format(**config) + vm.id
        hosts[alias] = {"ansible_host": address, "bcc_instance_id": vm.id}
    if missing:
        raise ValueError("Not found in account/region: " + ", ".join(sorted(missing)))
    return {"all": {"children": {"pilot": {"hosts": hosts}}}}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("config", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    config = json.loads(args.config.read_text())
    for field in ("project", "region"):
        if not re.fullmatch("[a-z0-9][a-z0-9-]*", config[field]):
            raise ValueError(f"Invalid {field}")
    if config["environment"] not in {"prd", "stg", "plf"}:
        raise ValueError("Invalid environment")
    ids = config["pilot_ids"]
    if not isinstance(ids, list) or not all(re.fullmatch("[a-zA-Z0-9-]+", i) for i in ids):
        raise ValueError("Invalid pilot_ids")
    creds = BceCredentials(os.environ["BCE_ACCESS_KEY_ID"], os.environ["BCE_SECRET_ACCESS_KEY"])
    client = BccClient(BceClientConfiguration(
        credentials=creds, protocol=protocol.HTTPS,
        endpoint=f"bcc.{config['region']}.baidubce.com",
    ))
    result = inventory(config, list_instances(client))
    with tempfile.NamedTemporaryFile(mode="w", dir=args.output.parent, delete=False) as f:
        yaml.safe_dump(result, f, sort_keys=True)
    os.replace(f.name, args.output)


if __name__ == "__main__":
    try:
        main()
    except (KeyError, ValueError, OSError) as error:
        sys.exit(str(error))

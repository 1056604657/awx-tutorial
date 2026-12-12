#!/usr/bin/env python3
"""AWX SCM inventory source for one cloud account and region."""
import argparse
import ipaddress
import json
import os
import re
import sys


def baidu_instances(region, access_key, secret_key):
    from baidubce import protocol
    from baidubce.auth.bce_credentials import BceCredentials
    from baidubce.bce_client_configuration import BceClientConfiguration
    from baidubce.services.bcc.bcc_client import BccClient
    from baidu.snapshot import list_instances

    client = BccClient(BceClientConfiguration(
        credentials=BceCredentials(access_key, secret_key),
        protocol=protocol.HTTPS, endpoint=f"bcc.{region}.baidubce.com",
    ))
    for vm in list_instances(client):
        if vm.status == "Running":
            yield vm.id, vm.internal_ip


def volc_instances(region, access_key, secret_key):
    from volcenginesdkcore import ApiClient, Configuration
    from volcenginesdkecs import DescribeInstancesRequest, ECSApi

    config = Configuration()
    config.ak, config.sk, config.region = access_key, secret_key, region
    client = ECSApi(ApiClient(config))
    token = None
    seen = set()
    while True:
        page = client.describe_instances(DescribeInstancesRequest(max_results=100, next_token=token))
        if not isinstance(page.instances, list):
            raise ValueError("Invalid ECS instance list")
        for vm in page.instances:
            if (vm.status or "").lower() == "running":
                addresses = [nic.primary_ip_address for nic in vm.network_interfaces or []
                             if (nic.type or "").lower() == "primary"]
                if len(addresses) != 1:
                    raise ValueError(f"Expected one primary interface on {vm.instance_id}")
                yield vm.instance_id, addresses[0]
        token = page.next_token
        if not token:
            return
        if token in seen:
            raise ValueError("Repeated ECS NextToken")
        seen.add(token)


def build_inventory(prefix, instances, pilot_ids):
    hosts = {}
    pilot = []
    missing = set(pilot_ids)
    for instance_id, address in instances:
        if not isinstance(instance_id, str) or not re.fullmatch(r"[a-zA-Z0-9-]+", instance_id):
            raise ValueError("Invalid cloud instance ID")
        alias = f"{prefix}-{instance_id}"
        if alias in hosts:
            raise ValueError(f"Duplicate instance {instance_id}")
        hosts[alias] = {"ansible_host": str(ipaddress.IPv4Address(address)),
                        "cloud_instance_id": instance_id}
        if instance_id in pilot_ids:
            pilot.append(alias)
            missing.discard(instance_id)
    if missing:
        raise ValueError("Pilot IDs missing from running instances: " + ", ".join(sorted(missing)))
    return {"_meta": {"hostvars": hosts}, "cloud_discovered": {"hosts": sorted(hosts)},
            "pilot": {"hosts": sorted(pilot)}}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--list", action="store_true")
    mode.add_argument("--host")
    args = parser.parse_args()
    if args.host is not None:
        print("{}")  # Host variables are supplied with --list.
        return
    provider = os.environ["CLOUD_PROVIDER"]
    project = os.environ["CLOUD_PROJECT"]
    env = os.environ["CLOUD_ENVIRONMENT"]
    region = os.environ["CLOUD_REGION"]
    if env not in {"prd", "stg", "plf"} or not all(
        re.fullmatch(r"[a-z0-9][a-z0-9-]*", part) for part in (project, region)
    ):
        raise ValueError("Invalid project, environment or region")
    providers = {"baidu": ("bce", baidu_instances), "volcengine": ("volc", volc_instances)}
    if provider not in providers:
        raise ValueError("CLOUD_PROVIDER must be baidu or volcengine")
    label, discover = providers[provider]
    pilot_ids = {x.strip() for x in os.getenv("PILOT_INSTANCE_IDS", "").split(",") if x.strip()}
    instances = discover(region, os.environ["CLOUD_ACCESS_KEY"], os.environ["CLOUD_SECRET_KEY"])
    result = build_inventory(f"{label}-{project}-{env}-{region}", instances, pilot_ids)
    print(json.dumps(result, sort_keys=True))


if __name__ == "__main__":
    try:
        main()
    except (KeyError, ValueError, ImportError) as exc:
        sys.exit(str(exc))
    except Exception as exc:
        # Provider exception bodies may include request details.
        sys.exit(f"Cloud discovery failed ({type(exc).__name__}); check endpoint, IAM and network")

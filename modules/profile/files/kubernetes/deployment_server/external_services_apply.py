#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Deploy additions to the external-services release of admin_ng to a Kubernetes cluster.

Puppet writes the addresses of the services outside Kubernetes to the general values file of
each cluster. When this file changes, a systemd path unit starts this script.

The script deploys only additions: new services, instances, addresses and ports. It gives
helmfile an extra values file that also contains all the items of the deployed release, so
the deployment removes nothing. Puppet also removes the addresses of a host while the host is
reimaged, and an automatic removal can block the traffic to the host when it comes back. An
operator deploys removals manually. The HelmfileAdminNGPendingChanges alert shows them.

The script stops if helmfile would install, uninstall or upgrade the chart of the release.
When the script stops or fails, it exits with status 1. Then the systemd unit fails and the
SystemdUnitFailed alert fires.
"""
import argparse
import copy
import fcntl
import json
import logging
import os
import re
import shlex
import subprocess
import sys
import tempfile
import time
from pathlib import Path

import yaml

ADMIN_NG_HELMFILE = Path("/srv/deployment-charts/helmfile.d/admin_ng/helmfile.yaml")
GENERAL_VALUES_PATH = "/etc/helmfile-defaults/general-{cluster}.yaml"
KUBECONFIG_PATH = "/etc/kubernetes/admin-{cluster}.config"
RELEASE_NAME = "external-services"
RELEASE_NAMESPACE = "external-services"
DEFINITIONS_KEY = "external_services_definitions"
SAL_LOG_COMMAND = "/usr/local/bin/helmfile_log_sal"
# The same values as /etc/profile.d/kube-env.sh, for runs that do not use a login shell.
HELM_ENVIRONMENT = {
    "HELM_HOME": "/etc/helm",
    "HELM_CONFIG_HOME": "/etc/helm",
    "HELM_DATA_HOME": "/usr/share/helm",
    "HELM_CACHE_HOME": "/var/cache/helm",
}
# The Puppet agent keeps this file during a run. The file contains the PID of the agent.
PUPPET_RUN_LOCK_PATH = Path("/var/lib/puppet/state/agent_catalog_run.lock")
# This lock lets the script deploy to only one cluster at a time.
SCRIPT_LOCK_PATH = Path("/run/lock/external-services-apply.lock")
# The script stops after this time. TimeoutStartSec of the systemd unit is longer.
RUN_SECONDS = 45 * 60
# The script starts "helmfile apply" only if this time is left. The helm timeout is 600 seconds.
APPLY_SECONDS = 15 * 60
# The script stops if a read-only helm or helmfile command takes longer than this time.
COMMAND_TIMEOUT_SECONDS = 5 * 60
POLL_SECONDS = 10
# Puppet can change the values file while the script runs. Then the script examines the file
# again, but not more than this number of times.
MAX_PASSES = 3


class AutoApplyError(Exception):
    """The script cannot deploy the change."""


def normalize_address(address: str) -> str:
    """Return the address without a prefix length, because the chart removes it too."""
    return str(address).split("/")[0]


def service_ports(service: dict) -> list:
    """Return the ports in the _meta of a service."""
    return (service.get("_meta") or {}).get("ports") or []


def addresses_by_instance(definitions: dict) -> dict[tuple[str, str], set[str]]:
    """Return the addresses of each instance of each service."""
    instance_addresses = {}
    for service_name, service in definitions.items():
        for instance_name, addresses in (service.get("instances") or {}).items():
            instance_addresses[(service_name, instance_name)] = {
                normalize_address(address) for address in addresses or []
            }
    return instance_addresses


def merge_definitions(deployed: dict, desired: dict) -> dict:
    """Return the desired definitions, plus each item that only the deployed release has.

    The result has all the services, instances and addresses of the deployed release. If the
    desired _meta of a service does not have all the deployed ports, the result keeps the
    deployed _meta.
    """
    merged = copy.deepcopy(desired)
    for service_name, deployed_service in deployed.items():
        if service_name not in merged:
            merged[service_name] = copy.deepcopy(deployed_service)
            continue
        merged_service = merged[service_name]
        desired_ports = service_ports(merged_service)
        if any(port not in desired_ports for port in service_ports(deployed_service)):
            merged_service["_meta"] = copy.deepcopy(deployed_service.get("_meta"))
        merged_instances = merged_service.get("instances") or {}
        merged_service["instances"] = merged_instances
        for instance_name, deployed_addresses in (deployed_service.get("instances") or {}).items():
            addresses = list(merged_instances.get(instance_name) or [])
            known_addresses = {normalize_address(address) for address in addresses}
            for address in deployed_addresses or []:
                if normalize_address(address) not in known_addresses:
                    addresses.append(address)
                    known_addresses.add(normalize_address(address))
            merged_instances[instance_name] = addresses
    return merged


def canonical_definitions(definitions: dict) -> dict:
    """Return the definitions in a form that ignores the order and prefix of the addresses."""
    return {
        service_name: {
            **service,
            "instances": {
                instance_name: sorted({normalize_address(address) for address in addresses or []})
                for instance_name, addresses in (service.get("instances") or {}).items()
            },
        }
        for service_name, service in definitions.items()
    }


def describe_changes(before: dict, after: dict) -> list[str]:
    """Return a description of each difference between two sets of definitions."""
    changes = [f"add service {name}" for name in sorted(after.keys() - before.keys())]
    changes += [f"remove service {name}" for name in sorted(before.keys() - after.keys())]
    for name in sorted(before.keys() & after.keys()):
        if before[name].get("_meta") != after[name].get("_meta"):
            changes.append(f"change the _meta (ports) of service {name}")
    before_addresses = addresses_by_instance(before)
    after_addresses = addresses_by_instance(after)
    for instance in sorted(before_addresses.keys() | after_addresses.keys()):
        old_addresses = before_addresses.get(instance, set())
        new_addresses = after_addresses.get(instance, set())
        if new_addresses - old_addresses:
            added = ", ".join(sorted(new_addresses - old_addresses))
            changes.append(f"{'/'.join(instance)}: add {added}")
        if old_addresses - new_addresses:
            removed = ", ".join(sorted(old_addresses - new_addresses))
            changes.append(f"{'/'.join(instance)}: remove {removed}")
    return changes


def run_command(command: list[str]) -> str:
    """Run a read-only command and return its standard output."""
    try:
        result = subprocess.run(
            command, capture_output=True, text=True, check=False, timeout=COMMAND_TIMEOUT_SECONDS
        )
    except subprocess.TimeoutExpired as error:
        raise AutoApplyError(
            f"{shlex.join(command)} did not end in {COMMAND_TIMEOUT_SECONDS} seconds"
        ) from error
    if result.returncode != 0:
        raise AutoApplyError(f"{shlex.join(command)} failed: {result.stderr.strip()}")
    return result.stdout


def helmfile_command(cluster: str, *helmfile_arguments: str) -> list[str]:
    """Return a helmfile command for the release in the admin_ng environment of the cluster."""
    return [
        "/usr/bin/helmfile", "--file", str(ADMIN_NG_HELMFILE), "--environment", cluster,
        "--selector", f"name={RELEASE_NAME}", *helmfile_arguments,
    ]


def helm_command(cluster: str, *helm_arguments: str) -> list[str]:
    """Return a helm command for the namespace of the release in the cluster."""
    return [
        "/usr/bin/helm", *helm_arguments, "--namespace", RELEASE_NAMESPACE,
        "--kubeconfig", KUBECONFIG_PATH.format(cluster=cluster),
    ]


def latest_chart_version(chart_reference: str) -> str:
    """Return the latest version of the chart in the local index of its Helm repository."""
    search_command = ["/usr/bin/helm", "search", "repo", chart_reference, "--output", "json"]
    charts = json.loads(run_command(search_command))
    versions = [chart["version"] for chart in charts if chart.get("name") == chart_reference]
    if len(versions) != 1:
        raise AutoApplyError(f"cannot find the latest version of {chart_reference}")
    return versions[0]


def check_release(cluster: str) -> None:
    """Stop if helmfile would install, uninstall or upgrade the chart of the release."""
    releases = json.loads(run_command(helmfile_command(cluster, "list", "--output", "json")))
    if len(releases) != 1 or not releases[0].get("installed"):
        raise AutoApplyError(f"helmfile does not install {RELEASE_NAME} in {cluster}")
    chart_reference = releases[0]["chart"]
    target_version = releases[0].get("version") or latest_chart_version(chart_reference)
    target_chart = f"{chart_reference.split('/')[-1]}-{target_version}"

    list_command = helm_command(cluster, "list", "--all", "--filter", f"^{RELEASE_NAME}$")
    deployed_releases = json.loads(run_command([*list_command, "--output", "json"]))
    if len(deployed_releases) != 1:
        raise AutoApplyError(f"{RELEASE_NAME} is not deployed. Install it manually")
    if deployed_releases[0]["status"] != "deployed":
        raise AutoApplyError(f"the status of the release is {deployed_releases[0]['status']}")
    if deployed_releases[0]["chart"] != target_chart:
        raise AutoApplyError(
            f"helmfile would change the chart from {deployed_releases[0]['chart']} to "
            f"{target_chart}. Deploy the new chart manually"
        )


def get_deployed_definitions(cluster: str) -> dict:
    """Return the definitions in the values of the deployed release."""
    get_command = helm_command(cluster, "get", "values", RELEASE_NAME, "--output", "json")
    values = json.loads(run_command(get_command)) or {}
    definitions = values.get(DEFINITIONS_KEY) or {}
    if not isinstance(definitions, dict):
        raise AutoApplyError(f"the {DEFINITIONS_KEY} of the deployed release are not a mapping")
    return definitions


def get_desired_definitions(values_text: str) -> dict:
    """Return the definitions in the text of the general values file."""
    values = yaml.safe_load(values_text)
    definitions = values.get(DEFINITIONS_KEY) if isinstance(values, dict) else None
    if not isinstance(definitions, dict) or not definitions:
        raise AutoApplyError(f"the general values file has no {DEFINITIONS_KEY}")
    return definitions


def log_to_sal(cluster: str, change_count: int) -> None:
    """Tell the Server Admin Log that this script, not an operator, runs the next apply."""
    message = (
        f"[{cluster}] external-services-auto-apply: deploy {change_count} change(s) "
        "from Puppet (T442599)"
    )
    try:
        subprocess.run([SAL_LOG_COMMAND, "apply", message], check=False, timeout=60)
    except (OSError, subprocess.TimeoutExpired) as error:
        logging.warning("Cannot log to the SAL: %s", error)


def run_helmfile(cluster: str, helmfile_arguments: list[str]) -> None:
    """Run helmfile for the release and show its output."""
    command = helmfile_command(cluster, *helmfile_arguments)
    logging.info("Run: %s", shlex.join(command))
    if subprocess.run(command, check=False).returncode != 0:
        raise AutoApplyError("helmfile failed")


def deploy(cluster: str, values_text: str, dry_run: bool, deadline: float) -> None:
    """Deploy the additions in the values text to the cluster."""
    desired = get_desired_definitions(values_text)
    check_release(cluster)
    deployed = get_deployed_definitions(cluster)
    merged = merge_definitions(deployed, desired)
    for change in describe_changes(merged, desired):
        logging.warning("Deploy this change manually: %s", change)
    changes = describe_changes(deployed, merged)
    for change in changes:
        logging.info("Deploy: %s", change)
    if not dry_run and canonical_definitions(merged) == canonical_definitions(deployed):
        logging.info("There are no additions to deploy.")
        return
    if time.monotonic() + APPLY_SECONDS > deadline:
        raise AutoApplyError("there is not sufficient time to apply the change")

    with tempfile.NamedTemporaryFile("w", prefix="external-services-", suffix=".yaml") as values:
        yaml.safe_dump({DEFINITIONS_KEY: merged}, values)
        values.flush()
        if dry_run:
            run_helmfile(cluster, ["diff", "--values", values.name, "--context", "5"])
            logging.info("This is a dry run. The script does not apply the change.")
            return
        log_to_sal(cluster, len(changes))
        run_helmfile(cluster, ["apply", "--values", values.name, "--context", "5"])


def puppet_run_in_progress() -> bool:
    """Return True if a Puppet agent run is in progress."""
    try:
        agent_pid = int(PUPPET_RUN_LOCK_PATH.read_text())
    except FileNotFoundError:
        return False
    except ValueError:
        # The agent writes its PID to the file after it makes the file.
        return True
    return Path(f"/proc/{agent_pid}").exists()


def wait_for_puppet_run(deadline: float) -> None:
    """Wait until the Puppet agent run is complete, so that all its changes are in place."""
    if not puppet_run_in_progress():
        return
    logging.info("A Puppet agent run is in progress. Wait until it is complete.")
    while puppet_run_in_progress():
        if time.monotonic() > deadline:
            raise AutoApplyError("the Puppet agent run did not end in time")
        time.sleep(POLL_SECONDS)


def lock_script(script_lock, deadline: float) -> None:
    """Wait until other runs of this script end, then lock them out."""
    logged = False
    while True:
        try:
            fcntl.flock(script_lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            return
        except BlockingIOError:
            if time.monotonic() > deadline:
                raise AutoApplyError("another run of this script did not end in time")
            if not logged:
                logging.info("Another run of this script is in progress. Wait until it ends.")
                logged = True
            time.sleep(POLL_SECONDS)


def main() -> int:
    """Deploy the additions to the cluster in the arguments."""
    parser = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter
    )
    parser.add_argument(
        "cluster", help="the name of the cluster in helmfile.d/admin_ng, e.g. dse-k8s-eqiad"
    )
    parser.add_argument(
        "--values-file",
        help=f"the general values file of the cluster (default: {GENERAL_VALUES_PATH})",
    )
    parser.add_argument(
        "--dry-run", action="store_true", help="show the diff, but do not apply it"
    )
    args = parser.parse_args()
    if not re.fullmatch(r"[a-z0-9-]+", args.cluster):
        parser.error(f"the cluster name is not valid: {args.cluster}")
    logging.basicConfig(level=logging.INFO, format="%(levelname)s: %(message)s")
    for name, value in HELM_ENVIRONMENT.items():
        os.environ.setdefault(name, value)

    deadline = time.monotonic() + RUN_SECONDS
    values_path = Path(args.values_file or GENERAL_VALUES_PATH.format(cluster=args.cluster))
    try:
        with SCRIPT_LOCK_PATH.open("w") as script_lock:
            lock_script(script_lock, deadline)
            for _ in range(MAX_PASSES):
                wait_for_puppet_run(deadline)
                values_text = values_path.read_text()
                deploy(args.cluster, values_text, args.dry_run, deadline)
                if values_path.read_text() == values_text:
                    return 0
                logging.info("Puppet changed %s during the run. Examine it again.", values_path)
            raise AutoApplyError(f"Puppet changed {values_path} during {MAX_PASSES} runs")
    except (AutoApplyError, OSError, ValueError, yaml.YAMLError) as error:
        logging.error("Cannot deploy %s to %s: %s", RELEASE_NAME, args.cluster, error)
        logging.error(
            "When the cause is fixed, start the systemd unit again to clear the alert: "
            "systemctl start external-services-auto-apply-%s.service", args.cluster
        )
        return 1


if __name__ == "__main__":
    sys.exit(main())

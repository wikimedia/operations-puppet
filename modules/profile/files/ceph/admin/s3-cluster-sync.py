#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""
Compare or sync objects between two S3-compatible model storage clusters
(thanos-swift, dpe-ceph-eqiad, dpe-ceph-codfw), via rclone.

The storage is user-controlled, so file size is treated as a sufficient
integrity signal.

Credentials are read from existing s3cmd-style config files and passed to
rclone via environment variables, avoiding tempfiles that might be left behind.

This script's "sync" mode is one-way and strictly additive: it adds or updates
objects on dst to match src, and never removes anything. This is deliberately
NOT the same as rclone's own "sync" command, which makes dst an exact mirror of
src by deleting anything on dst that src doesn't have. That would be unsafe:
for example, a model uploaded straight to one Ceph cluster and never written to
Thanos-Swift must not get deleted just because the "source" side of a given run
doesn't have it. "sync" mode therefore runs rclone's "copy" command, not its
"sync" command. See the comment next to that call in main() below.
"""

import argparse
import configparser
import os
import subprocess
import sys

CONFIG_DIR = "/etc/s3cmd/cfg.d"
# Same convention/paths as model-upload.py's CLUSTER_CONFIG_FILES. Kept in
# sync with that script by hand; "thanos-swift" keeps the pre-existing
# ml-team.cfg name since that cluster is going away in the mid-term anyway.
CLUSTER_CONFIG_FILES = {
    "thanos-swift": f"{CONFIG_DIR}/ml-team.cfg",
    "dpe-ceph-eqiad": f"{CONFIG_DIR}/dpe-ceph-eqiad.cfg",
    "dpe-ceph-codfw": f"{CONFIG_DIR}/dpe-ceph-codfw.cfg",
}
DEFAULT_BUCKET = "wmf-ml-models"
DEFAULT_BWLIMIT = "10M"


def load_s3cmd_config(path: str) -> dict:
    """Read access_key/secret_key/host_base out of an s3cmd-style config file."""
    if not os.path.exists(path):
        print(f"ERROR: Config file not found: {path}", file=sys.stderr)
        sys.exit(1)
    parser = configparser.ConfigParser()
    parser.read(path)
    section = parser["default"]
    return {
        "access_key": section["access_key"],
        "secret_key": section["secret_key"],
        "endpoint": section["host_base"],
    }


def resolve_config_file(cluster: str, config_file: str) -> str:
    """Return the s3cmd-style config path to use for one side (src or dst).

    An explicit config file always wins over a cluster name, same
    precedence as model-upload.py's --config-file vs --s3-cluster.
    """
    if config_file:
        return config_file
    if not cluster:
        print("ERROR: need either a cluster name or an explicit config file", file=sys.stderr)
        sys.exit(1)
    if cluster not in CLUSTER_CONFIG_FILES:
        known = ", ".join(sorted(CLUSTER_CONFIG_FILES))
        print(f"ERROR: Unknown cluster '{cluster}'. Known clusters: {known}.", file=sys.stderr)
        sys.exit(1)
    return CLUSTER_CONFIG_FILES[cluster]


def rclone_remote_env(remote_name: str, creds: dict) -> dict:
    """Environment variables that define one rclone remote."""
    prefix = f"RCLONE_CONFIG_{remote_name.upper()}_"
    return {
        f"{prefix}TYPE": "s3",
        f"{prefix}PROVIDER": "Other",
        f"{prefix}ACCESS_KEY_ID": creds["access_key"],
        f"{prefix}SECRET_ACCESS_KEY": creds["secret_key"],
        f"{prefix}ENDPOINT": creds["endpoint"],
        f"{prefix}REGION": "us-east-1",
        f"{prefix}FORCE_PATH_STYLE": "true",
        # The bucket already exists; skip rclone's own existence probe.
        f"{prefix}NO_CHECK_BUCKET": "true",
    }


def remote_path(remote_name: str, bucket: str, path: str) -> str:
    remote = f"{remote_name}:{bucket}"
    if path:
        remote += f"/{path.strip('/')}"
    return remote


def run_rclone(args: list, env_overrides: dict) -> int:
    env = os.environ.copy()
    env.update(env_overrides)
    # Never let rclone fall back to reading an ambient config file on disk.
    env["RCLONE_CONFIG"] = "/dev/null"
    cmd = ["rclone"] + args
    print("+ " + " ".join(cmd))
    return subprocess.run(cmd, env=env).returncode


def add_common_args(parser: argparse.ArgumentParser) -> None:
    known = ", ".join(sorted(CLUSTER_CONFIG_FILES))
    parser.add_argument("--src-cluster", help=f"Source cluster name ({known})")
    parser.add_argument(
        "--src-config-file",
        help="Explicit s3cmd-style config file for the source. Overrides --src-cluster.",
    )
    parser.add_argument("--dst-cluster", help=f"Destination cluster name ({known})")
    parser.add_argument(
        "--dst-config-file",
        help="Explicit s3cmd-style config file for the destination. Overrides --dst-cluster.",
    )
    parser.add_argument(
        "--bucket",
        default=DEFAULT_BUCKET,
        help="Bucket name, same on both sides (default: %(default)s)",
    )
    parser.add_argument(
        "--path",
        default="",
        help="Optional prefix within the bucket, to limit the comparison/copy to one model",
    )
    parser.add_argument(
        "--progress",
        "-p",
        action="store_true",
        help="Show rclone's live transfer/listing progress (useful for large directories)",
    )


def main() -> None:
    parser = argparse.ArgumentParser(
        description=(
            "Compare or copy objects between two S3-compatible model storage "
            "clusters. Trusts file sizes."
        ),
    )
    subparsers = parser.add_subparsers(dest="mode", required=True)

    compare_parser = subparsers.add_parser(
        "compare", help="Report differences between two clusters. Makes no changes."
    )
    add_common_args(compare_parser)

    sync_parser = subparsers.add_parser(
        "sync",
        help=(
            "One-way copy: add/update objects on dst to match src. Never "
            "deletes anything on dst that src doesn't have (runs rclone's "
            "'copy', not its 'sync')."
        ),
    )
    add_common_args(sync_parser)
    sync_parser.add_argument(
        "--bwlimit",
        default=DEFAULT_BWLIMIT,
        help="rclone bandwidth limit, e.g. 10M, or 'off' to disable (default: %(default)s)",
    )
    sync_parser.add_argument(
        "--dry-run", action="store_true", help="Show what would be copied without copying anything"
    )

    args = parser.parse_args()

    src_config = resolve_config_file(args.src_cluster, args.src_config_file)
    dst_config = resolve_config_file(args.dst_cluster, args.dst_config_file)
    src_creds = load_s3cmd_config(src_config)
    dst_creds = load_s3cmd_config(dst_config)

    env = {}
    env.update(rclone_remote_env("src", src_creds))
    env.update(rclone_remote_env("dst", dst_creds))

    src_path = remote_path("src", args.bucket, args.path)
    dst_path = remote_path("dst", args.bucket, args.path)

    print(f"src: {src_config} ({src_creds['endpoint']}) -> {src_path}")
    print(f"dst: {dst_config} ({dst_creds['endpoint']}) -> {dst_path}")

    if args.mode == "compare":
        cmd = ["check", "--size-only", src_path, dst_path]
        if args.progress:
            cmd += ["--progress"]
        rc = run_rclone(cmd, env)
        print("OK: no differences found" if rc == 0 else
              f"DIFFERENCES FOUND (rclone exit code {rc})")
        sys.exit(rc)

    # "sync" here deliberately maps to rclone's "copy", not its "sync":
    # rclone sync deletes anything on dst that src doesn't have.
    cmd = ["copy", "--size-only", src_path, dst_path]
    if args.bwlimit and args.bwlimit != "off":
        cmd += ["--bwlimit", args.bwlimit]
    if args.dry_run:
        cmd += ["--dry-run"]
    if args.progress:
        cmd += ["--progress"]
    sys.exit(run_rclone(cmd, env))


if __name__ == "__main__":
    main()

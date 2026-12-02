<!-- SPDX-License-Identifier: Apache-2.0 -->

# extbackups

Configures hosts for copying existing backups to cloud storage with restic.

An external orchestrator (not in this repository) finds the backups and queues a
`restic backup` job through `atd` on the host holding them. restic talks to a service
layer, `rclone serve restic`, running in a podman pod (via `podman-compose`), which
stores the data on a cloud remote. The pod currently runs on the same host but can
be moved elsewhere.

This module only configures the hosts:

* `extbackups::server` installs `at`, `podman` and `podman-compose` and manages
  `/etc/extbackups/{compose.yaml,rclone.conf,htpasswd}`. TLS certificate paths are
  passed in (the profile uses `profile::pki::get_cert`). `--private-repos` is used,
  so every htpasswd user can only reach the repository under `/<user>/`. `--append-only`
  is on by default.
* `extbackups::client` installs `at` and `restic` and writes
  `/etc/extbackups/restic.key` (the instance key) and `/etc/extbackups/restic.env`
  (`RESTIC_REPOSITORY`, `RESTIC_PASSWORD_FILE`, `RESTIC_CACERT`). Jobs source the env
  file, so the orchestrator never handles secrets.

Profiles: `profile::extbackups::server` and `profile::extbackups::client`; hiera in
`hieradata/common/profile/extbackups/`. No role or node is assigned yet.

## Keys

Each backup repository has a **master key** and one **key per instance**:

* The master key is kept in private hiera (`profile::extbackups::master_key`) and is
  never deployed to any host.
* The instance key is `profile::extbackups::client::instance_key` (private hiera,
  normally per host) and is the only restic key deployed.
* The repository `/<instance>/` is prepared once, out of band: `restic init` with the
  master key, then `restic key add` for the instance key. Pruning an append-only
  repository also needs the master key.

The `rest_password` is embedded in the repository URL, so it must be URL-safe.

## Private hiera

`profile::extbackups::server::{remote_secrets,users,htpasswd_salt}` and
`profile::extbackups::client::{rest_password,instance_key}`. Dummy values are needed in
`labs/private` for CI to compile with real values; until then the lookups default to
empty and the classes only fail when `ensure => present`.

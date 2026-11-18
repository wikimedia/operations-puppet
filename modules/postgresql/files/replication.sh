#!/bin/bash
# SPDX-License-Identifier: Apache-2.0
#
# Stop or resume streaming replication on a Postgres replica.
#
# primary_conninfo holds the replication password. The script never prints it and
# never passes it on a command line, where ps and cumin logs would show it.
#
# How it works
# ------------
# A replica connects to the primary with primary_conninfo, and the primary streams
# its WAL (Write-Ahead Log) to it. ALTER SYSTEM writes to
# <data_dir>/postgresql.auto.conf. Postgres reads that file last, so it overrides
# /etc/postgresql/<version>/main/slave.conf (Puppet). A reload applies the change
# without a restart.
#
# `stop` saves the current value to <data_dir>/primary_conninfo.stopped, then sets
# primary_conninfo to ''. The replica disconnects from the primary but stays a
# read-only standby, because standby.signal is still in the data directory.
#
# `start` restores the saved value instead of using ALTER SYSTEM RESET. RESET would
# fall back to primary_conninfo in slave.conf. But on a replica rebuilt with
# pg-resync-replica, pg_basebackup -R writes the value the replica actually uses to
# postgresql.auto.conf, so the slave.conf value was never in use. This also means
# a primary_conninfo change in slave.conf has no effect on this host.
#
# States
# ------
# primary_conninfo  saved file  meaning
# set               no          replicating (normal), or a start that timed out
#                               (the WAL receiver may not be streaming yet)
# empty             yes         stopped by this script, or a stop that timed out
#                               (the WAL receiver may still run)
# empty             no          not stopped by this script: unknown state
# set               yes         an earlier run failed partway
set -e
set -u
set -o pipefail
WAIT_SECONDS=60
# Set while a temporary file exists, so that the EXIT trap can remove it.
TMP_FILE=""
PSQL_OPTS=(--no-psqlrc --quiet --tuples-only --no-align --set ON_ERROR_STOP=1)
function show_help() {
    local name="${0##*/}"
    echo "Show, stop or start streaming replication on the local Postgres replica."
    echo
    echo "Usage: ${name} {status|stop|start} [pg_version]"
    echo "  status  print the replication state (works on a primary too)"
    echo "  stop    save primary_conninfo to <data_dir>/primary_conninfo.stopped,"
    echo "          then clear it and reload, so the replica disconnects from the primary"
    echo "  start   restore primary_conninfo from that file and reload"
    echo
    echo "pg_version is the major version, for example 15. Default: the newest"
    echo "version that postgresql-common supports on this host."
    echo
    echo "Run as root. stop and start only work on a replica."
    echo "Every action prints the status at the end."
    echo
    echo "Example: ${name} stop 15"
    echo "Exit codes: 0 success, non-zero on error"
}
function fail() {
    echo "ERROR: $*" >&2
    exit 1
}
function cleanup() {
    if [ -n "$TMP_FILE" ]; then
        rm -f "$TMP_FILE"
    fi
}
# Declare each local on its own line: "local x=$(run_sql ...)" ignores a psql error.
function run_sql() {
    runuser -u postgres -- psql --cluster "${POSTGRES_VERSION}/main" "${PSQL_OPTS[@]}" -c "$1"
}
# Read the SQL from stdin, so that secrets in it do not show in ps or in cumin logs.
function run_sql_stdin() {
    runuser -u postgres -- psql --cluster "${POSTGRES_VERSION}/main" "${PSQL_OPTS[@]}" -f -
}
# Print the WAL receiver status, for example "streaming". "none" is not a Postgres
# status: coalesce returns it when no WAL receiver runs (pg_stat_wal_receiver is empty).
function get_wal_receiver_status() {
    run_sql "SELECT coalesce((SELECT status FROM pg_stat_wal_receiver), 'none')"
}
# Print "t" on a replica and "f" on a primary. psql prints booleans as t or f.
function get_recovery_state() {
    run_sql "SELECT pg_is_in_recovery()"
}
# Print "set" or "empty". The comparison runs in SQL, so the password never
# reaches the output of the script.
function get_conninfo_state() {
    run_sql "SELECT CASE WHEN current_setting('primary_conninfo') <> '' THEN 'set' ELSE 'empty' END"
}
# Print "yes" if stop saved primary_conninfo to SAVED_FILE, otherwise "no".
function get_saved_file_state() {
    if [ -e "$SAVED_FILE" ]; then
        echo "yes"
    else
        echo "no"
    fi
}
# Wait until the WAL receiver status is $1. On timeout, exit with the message in $2.
function wait_for_wal_receiver() {
    local expected="$1"
    local timeout_message="$2"
    local status
    local i
    for ((i = 0; i < WAIT_SECONDS; i++)); do
        status=$(get_wal_receiver_status)
        if [ "$status" = "$expected" ]; then
            return 0
        fi
        sleep 1
    done
    # Exit instead of returning 1. To use a return value, a caller would need
    # `if ! wait_for_wal_receiver ...`, and that turns off set -e for everything
    # inside this function.
    fail "$timeout_message"
}
function stop_replication() {
    local conninfo_state
    local has_saved_file
    conninfo_state=$(get_conninfo_state)
    has_saved_file=$(get_saved_file_state)
    # See the state table at the top of this file.
    case "${conninfo_state}-${has_saved_file}" in
        set-no)
            # Replicating: continue below.
            ;;
        empty-yes)
            # A stop that timed out also leaves this state, so check the WAL receiver too.
            wait_for_wal_receiver "none" "primary_conninfo is empty, but the WAL receiver still runs after ${WAIT_SECONDS} seconds. Check the Postgres log"
            echo "Replication is already stopped"
            return 0
            ;;
        empty-no)
            fail "primary_conninfo is empty and ${SAVED_FILE} does not exist, so this script did not stop replication. Check postgresql.auto.conf and slave.conf, or run pg-resync-replica to rebuild this replica"
            ;;
        set-yes)
            fail "${SAVED_FILE} exists but primary_conninfo is set, so an earlier run failed partway. If status shows wal_receiver=streaming, delete ${SAVED_FILE} and run this again. Otherwise check the Postgres log"
            ;;
    esac
    # Write to a temporary file and then move it, so that a failure never leaves a
    # partial file.
    TMP_FILE=$(mktemp "${SAVED_FILE}.XXXXXX")
    run_sql "SHOW primary_conninfo" > "$TMP_FILE"
    # psql prints a newline even for an empty value, so check for any character,
    # not for the file size.
    if ! grep -q . "$TMP_FILE"; then
        fail "The saved primary_conninfo is empty"
    fi
    chown postgres:postgres "$TMP_FILE"
    chmod 0600 "$TMP_FILE"
    mv "$TMP_FILE" "$SAVED_FILE"
    TMP_FILE=""
    run_sql "ALTER SYSTEM SET primary_conninfo = ''"
    run_sql "SELECT pg_reload_conf()" > /dev/null
    wait_for_wal_receiver "none" "The WAL receiver still runs after ${WAIT_SECONDS} seconds. Check the Postgres log"
}
function start_replication() {
    local conninfo_state
    local has_saved_file
    local saved_conninfo
    local escaped_conninfo
    local quote="'"
    conninfo_state=$(get_conninfo_state)
    has_saved_file=$(get_saved_file_state)
    # See the state table at the top of this file.
    case "${conninfo_state}-${has_saved_file}" in
        empty-yes)
            # Stopped by this script: continue below.
            ;;
        set-no)
            # A start that timed out also leaves this state, so check the WAL receiver too.
            wait_for_wal_receiver "streaming" "primary_conninfo is set, but the WAL receiver is not streaming after ${WAIT_SECONDS} seconds. Check the Postgres log, and run pg-resync-replica if needed"
            echo "Replication is already running"
            return 0
            ;;
        empty-no)
            fail "primary_conninfo is empty and ${SAVED_FILE} does not exist, so there is no saved value to restore. Run pg-resync-replica to rebuild this replica"
            ;;
        set-yes)
            fail "${SAVED_FILE} exists but primary_conninfo is set, so an earlier run failed partway. If status shows wal_receiver=streaming, delete ${SAVED_FILE} and run this again. Otherwise check the Postgres log"
            ;;
    esac
    saved_conninfo=$(<"$SAVED_FILE")
    if [ -z "$saved_conninfo" ]; then
        fail "${SAVED_FILE} is empty"
    fi
    # Double each single quote to make a valid SQL string literal.
    escaped_conninfo=${saved_conninfo//$quote/$quote$quote}
    # Do not use ALTER SYSTEM RESET: see "How it works" at the top of this file.
    printf "ALTER SYSTEM SET primary_conninfo = '%s';\n" "$escaped_conninfo" | run_sql_stdin
    run_sql "SELECT pg_reload_conf()" > /dev/null
    # Remove the file now. With primary_conninfo set, it would look like a failed run (set-yes).
    rm "$SAVED_FILE"
    wait_for_wal_receiver "streaming" "The WAL receiver is not streaming after ${WAIT_SECONDS} seconds. The primary may have removed WAL that this replica needs. Check the Postgres log, and run pg-resync-replica if needed"
}
function print_status() {
    local is_replica
    local conninfo_state
    local has_saved_file
    local wal_receiver
    local sender_host
    local replay_lsn
    local replay_time
    is_replica=$(get_recovery_state)
    conninfo_state=$(get_conninfo_state)
    has_saved_file=$(get_saved_file_state)
    wal_receiver=$(get_wal_receiver_status)
    sender_host=$(run_sql "SELECT coalesce((SELECT sender_host FROM pg_stat_wal_receiver), '')")
    replay_lsn=$(run_sql "SELECT coalesce(pg_last_wal_replay_lsn()::text, '')")
    replay_time=$(run_sql "SELECT coalesce(pg_last_xact_replay_timestamp()::text, '')")
    echo "pg_version=${POSTGRES_VERSION}"
    echo "is_replica=${is_replica}"
    echo "primary_conninfo_state=${conninfo_state}"
    echo "saved_conninfo=${has_saved_file}"
    echo "saved_conninfo_file=${SAVED_FILE}"
    echo "wal_receiver=${wal_receiver}"
    echo "sender_host=${sender_host}"
    echo "last_replay_lsn=${replay_lsn}"
    echo "last_replay_time=${replay_time}"
}
trap cleanup EXIT
ACTION="${1:-}"
case "$ACTION" in
    -h|--help)
        show_help
        exit 0
        ;;
    status|stop|start)
        ;;
    *)
        show_help >&2
        exit 2
        ;;
esac
if [ $# -gt 2 ]; then
    show_help >&2
    exit 2
fi
if [ -n "${2:-}" ]; then
    POSTGRES_VERSION="$2"
else
    POSTGRES_VERSION=$(/usr/share/postgresql-common/supported-versions | tail -1)
fi
if [ "$(id -u)" -ne 0 ]; then
    fail "This script must run as root"
fi
# runuser keeps the current directory. If the postgres user cannot read it (for
# example /root), psql prints "could not change directory" warnings.
cd /
DATA_DIR=$(pg_conftool "$POSTGRES_VERSION" main show data_directory -s)
if [ ! -d "$DATA_DIR" ]; then
    fail "Postgres data dir not found at ${DATA_DIR}"
fi
# Keep the file in the data directory. pg-resync-replica rebuilds the data
# directory, so a stale saved file cannot outlive a rebuild.
SAVED_FILE="${DATA_DIR}/primary_conninfo.stopped"
if [ "$ACTION" != "status" ]; then
    is_replica=$(get_recovery_state)
    if [ "$is_replica" != "t" ]; then
        fail "This host is not a replica: pg_is_in_recovery() is false"
    fi
fi
case "$ACTION" in
    status)
        # Nothing to change: the status is printed below.
        ;;
    stop)
        stop_replication
        ;;
    start)
        start_replication
        ;;
esac
print_status
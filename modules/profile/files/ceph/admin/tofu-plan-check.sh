#!/bin/bash
# SPDX-License-Identifier: Apache-2.0
#
# Plan each OpenTofu root module of dpe-infra and export the results for Prometheus.
# The full output of each plan stays on this host, in /var/lib/tofu-plan-check, because
# the journal goes to the central syslog hosts.
#
# The script exits 1 if a plan fails. Changes do not make it fail: an alert in
# operations/alerts uses the tofu_plan_check_changes metric.

set -u
umask 077

RESOURCES_DIR=/srv/tofu-infra/resources
OUTPUT_DIR=/var/lib/tofu-plan-check
TEXTFILE=/var/lib/prometheus/node.d/tofu_plan_check.prom
TOFU=/usr/local/bin/tofu

errors=0
checked=0
changes_metrics=''
success_metrics=''

for module_dir in "${RESOURCES_DIR}"/*/; do
    # Use the same test as the CI of dpe-infra.
    [ -f "${module_dir}main.tf" ] || continue
    checked=$((checked + 1))
    module=$(basename "${module_dir}")
    output="${OUTPUT_DIR}/${module}.txt"

    if "${TOFU}" -chdir="${module_dir}" init -input=false -no-color > "${output}" 2>&1; then
        "${TOFU}" -chdir="${module_dir}" plan -detailed-exitcode -lock-timeout=15m \
            -input=false -no-color -concise >> "${output}" 2>&1
        status=$?
    else
        status=1
    fi

    case ${status} in
        0)
            echo "${module}: no changes"
            changes=0
            success=1
            ;;
        2)
            echo "${module}: changes found, see ${output}"
            changes=1
            success=1
            ;;
        *)
            echo "${module}: the plan failed, see ${output}"
            changes=0
            success=0
            errors=1
            ;;
    esac
    changes_metrics+="tofu_plan_check_changes{module=\"${module}\"} ${changes}"$'\n'
    success_metrics+="tofu_plan_check_success{module=\"${module}\"} ${success}"$'\n'
done

# Without root modules there are no metrics for the alert, so this is an error.
if [ "${checked}" -eq 0 ]; then
    echo "found no OpenTofu root modules in ${RESOURCES_DIR}"
    errors=1
fi

# Write the metrics to a temporary file and then rename it.
# The node exporter reads only the files that end in .prom, so it never reads a partial file.
if ! metrics_file=$(mktemp "${TEXTFILE}.XXXXXX"); then
    echo "cannot create a temporary file for ${TEXTFILE}"
    exit 1
fi
{
    echo '# HELP tofu_plan_check_changes 1 if the last plan of the OpenTofu root module found changes'
    echo '# TYPE tofu_plan_check_changes gauge'
    printf '%s' "${changes_metrics}"
    echo '# HELP tofu_plan_check_success 1 if the last plan of the OpenTofu root module had no error'
    echo '# TYPE tofu_plan_check_success gauge'
    printf '%s' "${success_metrics}"
    echo '# HELP tofu_plan_check_last_run_timestamp_seconds The time when the last check finished'
    echo '# TYPE tofu_plan_check_last_run_timestamp_seconds gauge'
    echo "tofu_plan_check_last_run_timestamp_seconds $(date +%s)"
} > "${metrics_file}"
if ! chmod 0644 "${metrics_file}" || ! mv "${metrics_file}" "${TEXTFILE}"; then
    echo "cannot write ${TEXTFILE}"
    rm -f "${metrics_file}"
    exit 1
fi

exit "${errors}"

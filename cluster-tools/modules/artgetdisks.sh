#!/bin/bash

set -euo pipefail

# Print the CSI disk report options and their defaults.
usage() {
    cat <<'EOF'
Usage: artdisks [--client kubectl|oc] [-d <csi_driver>] [-l <label_selector>] [-o <table|csv>]

Options:
  -d <csi_driver>      CSI driver to filter (default: disk.csi.azure.com)
  -l <label_selector>  Analyze only matching nodes (example: node-role.kubernetes.io/worker)
  -o <format>          Output format: table (default) or csv
  -h                   Show this help
EOF
}

# Count VolumeAttachments for one CSI driver across the selected nodes.
# Include nodes with zero matches and print a grand total as a table or CSV.
get-csi-disks-count() {
    local csi_driver="disk.csi.azure.com"
    local label_selector=""
    local output_format="table"
    local client nodes attachments_output node va_node va_attacher
    local total=0
    local -a selector_args=()
    local -A disk_count_by_node=()

    while getopts ":d:l:o:h" opt; do
        case "${opt}" in
            d) csi_driver="${OPTARG}" ;;
            l) label_selector="${OPTARG}" ;;
            o)
                output_format="${OPTARG}"
                if [[ "${output_format}" != "table" && "${output_format}" != "csv" ]]; then
                    echo "Invalid output format: ${output_format}" >&2
                    echo "Allowed values: table, csv" >&2
                    return 1
                fi
                ;;
            h)
                usage
                return 0
                ;;
            :)
                echo "Option -${OPTARG} requires a value." >&2
                usage >&2
                return 1
                ;;
            \?)
                echo "Invalid option: -${OPTARG}" >&2
                usage >&2
                return 1
                ;;
        esac
    done
    shift $((OPTIND - 1))

    if (($#)); then
        echo "Unexpected argument: $1" >&2
        return 1
    fi
    client=$(cluster-select-client) || return

    if [[ -n "${label_selector}" ]]; then
        selector_args=(-l "${label_selector}")
    fi
    if ! nodes="$("$client" get nodes "${selector_args[@]}" -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}')"; then
        echo "Failed to read nodes." >&2
        return 1
    fi

    if [[ -z "${nodes}" ]]; then
        echo "No nodes found for the provided selector." >&2
        return 1
    fi

    while IFS= read -r node; do
        disk_count_by_node["${node}"]=0
    done <<< "${nodes}"

    if ! attachments_output="$("$client" get volumeattachments.storage.k8s.io -o jsonpath='{range .items[*]}{.spec.nodeName}{"\t"}{.spec.attacher}{"\n"}{end}')"; then
        echo "Failed to read VolumeAttachments." >&2
        return 1
    fi

    while IFS=$'\t' read -r va_node va_attacher; do
        [[ -n "${va_node}" && "${va_attacher}" == "${csi_driver}" ]] || continue
        [[ -n "${disk_count_by_node[${va_node}]+x}" ]] || continue

        disk_count_by_node["${va_node}"]=$((disk_count_by_node["${va_node}"] + 1))
        total=$((total + 1))
    done <<< "${attachments_output}"

    if [[ "${output_format}" == "csv" ]]; then
        echo "node,csi_driver,attached_disks"
    else
        printf "%-45s %-25s %s\n" "NODE" "CSI_DRIVER" "ATTACHED_DISKS"
        printf "%-45s %-25s %s\n" "-----" "----------" "--------------"
    fi

    while IFS= read -r node; do
        if [[ "${output_format}" == "csv" ]]; then
            echo "${node},${csi_driver},${disk_count_by_node[${node}]}"
        else
            printf "%-45s %-25s %s\n" "${node}" "${csi_driver}" "${disk_count_by_node[${node}]}"
        fi
    done <<< "${nodes}"

    if [[ "${output_format}" == "csv" ]]; then
        echo "TOTAL,${csi_driver},${total}"
    else
        printf "%-45s %-25s %s\n" "TOTAL" "${csi_driver}" "${total}"
    fi
}

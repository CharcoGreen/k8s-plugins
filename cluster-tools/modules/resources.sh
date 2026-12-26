#!/bin/bash

# Display pod resource requests and limits using the selected client's table output.
get-resources() {
    local OPTIND=1 opt namespace client
    local columns='NAMESPACE:.metadata.namespace,NAME:.metadata.name,CONT_NAME:.spec.containers[*].name,CPU_REQ:.spec.containers[*].resources.requests.cpu,CPU_LIM:.spec.containers[*].resources.limits.cpu,REQ_MEM:.spec.containers[*].resources.requests.memory,MEM_LIM:.spec.containers[*].resources.limits.memory,STATUS:.status.phase,NODE_NAME:.spec.nodeName'
    local -a scope=()

    while getopts ':n:h' opt; do
        case "$opt" in
            n)
                namespace=${OPTARG,,}
                if [[ ! "$namespace" =~ ^[a-z0-9]([-a-z0-9]*[a-z0-9])?$ ]]; then
                    echo "Invalid namespace: $namespace" >&2
                    return 2
                fi
                scope=(-n "$namespace") ;;
            h) echo 'Usage: artresources [--client kubectl|oc] [-n NAMESPACE]'; return 0 ;;
            :) echo "Option -$OPTARG requires a value." >&2; return 2 ;;
            \?) echo "Unknown option: -$OPTARG" >&2; return 2 ;;
        esac
    done
    shift "$((OPTIND - 1))"
    if (($#)); then
        echo "Unexpected argument: $1" >&2
        return 2
    fi

    client=$(cluster-select-client) || return
    "$client" get pods "${scope[@]}" -o "custom-columns=$columns"
}

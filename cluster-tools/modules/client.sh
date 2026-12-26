#!/bin/bash

# Parse the shared client option and enforce the handler's supported clients.
cluster-run() {
    local CLUSTER_CLIENT_POLICY=$1 handler=$2 CLUSTER_CLIENT_OVERRIDE=""
    local -a args=()
    shift 2

    while (($#)); do
        case "$1" in
            --client)
                if (($# < 2)) || [[ "$2" == -* ]]; then
                    echo "Missing value for --client. Use kubectl or oc." >&2
                    return 2
                fi
                CLUSTER_CLIENT_OVERRIDE=$2
                shift ;;
            --client=*) CLUSTER_CLIENT_OVERRIDE=${1#*=} ;;
            --) args+=("$@"); break ;;
            *) args+=("$1"); shift; continue ;;
        esac
        case "$CLUSTER_CLIENT_OVERRIDE" in
            kubectl|oc) ;;
            *) echo "Unsupported client: $CLUSTER_CLIENT_OVERRIDE. Use kubectl or oc." >&2; return 2 ;;
        esac
        if [[ "$CLUSTER_CLIENT_POLICY" == oc && "$CLUSTER_CLIENT_OVERRIDE" != oc ]]; then
            echo 'This module requires oc and does not support kubectl.' >&2
            return 2
        fi
        shift
    done

    "$handler" "${args[@]}"
}

# Resolve the client once per invocation; never retry cluster operations on another client.
cluster-select-client() {
    local client=${CLUSTER_CLIENT_OVERRIDE:-${CLUSTER_TOOLS_CLIENT:-}}
    if [[ "${CLUSTER_CLIENT_POLICY:-portable}" == oc ]]; then
        client=oc
    elif [[ -z "$client" ]]; then
        case "${0##*/}" in
            kubectl-*) client=kubectl ;;
            oc-*) client=oc ;;
            *)
                if command -v kubectl >/dev/null 2>&1; then
                    client=kubectl
                else
                    client=oc
                fi ;;
        esac
    fi

    case "$client" in
        kubectl|oc) ;;
        *) echo "Unsupported client: $client. Use kubectl or oc." >&2; return 2 ;;
    esac
    if ! command -v "$client" >/dev/null 2>&1; then
        echo "Required client not found: $client" >&2
        return 2
    fi
    printf '%s\n' "$client"
}

# Check only the additional executables requested by the module.
cluster-require-commands() {
    local dependency
    for dependency in "$@"; do
        if ! command -v "$dependency" >/dev/null 2>&1; then
            echo "Required command not found: $dependency" >&2
            return 2
        fi
    done
}

# Populate a caller-provided array with the selected client and optional request flags.
cluster-build-client() {
    local -n _cluster_target=$1
    local _cluster_context=${2:-} _cluster_timeout=${3:-} _cluster_executable

    _cluster_executable=$(cluster-select-client) || return
    _cluster_target=("$_cluster_executable")
    [[ -z "$_cluster_context" ]] || _cluster_target+=(--context "$_cluster_context")
    [[ -z "$_cluster_timeout" ]] || _cluster_target+=("--request-timeout=$_cluster_timeout")
}

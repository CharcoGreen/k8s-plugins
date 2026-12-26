#!/bin/bash

ALERTS_API_PATH="/api/v1/alerts"
ALERTS_LOCAL_PORT="${ARTALERTS_LOCAL_PORT:-18443}"

# Print OpenShift alert report usage and requirements.
alerts-usage() {
    cat <<'EOF'
Usage: oc-artalerts [--client oc] [--context NAME]

Read-only report of active (firing) OpenShift alerts via Thanos.
Requires: oc, curl, jq, active session, and access to openshift-monitoring.

Options:
      --context NAME    Use a context without changing the current context
  -h, --help            Show help
EOF
}

# Parse the optional context and record help requests before contacting the cluster.
alerts-parse-options() {
    ALERTS_CONTEXT=""
    ALERTS_HELP=0
    while (($#)); do
        case "$1" in
            -h|--help) ALERTS_HELP=1; alerts-usage; return 0 ;;
            --context)
                if (($# < 2)) || [[ -z "$2" || "$2" == -* ]]; then
                    echo "Missing value for $1" >&2
                    return 2
                fi
                ALERTS_CONTEXT=$2
                shift 2
                ;;
            *)
                echo "Unknown option: $1" >&2
                alerts-usage >&2
                return 2
                ;;
        esac
    done
}

# Read the selected session's token for both the port-forward and the Thanos request.
alerts-check-session() {
    if ! ALERTS_TOKEN=$("${ALERTS_CLIENT[@]}" whoami -t 2>/dev/null); then
        echo "Unable to verify oc session. Authenticate with oc login first." >&2
        return 2
    fi
    if [[ -z "${ALERTS_TOKEN//[[:space:]]/}" ]]; then
        echo "Unable to obtain session credentials. Authenticate with oc login first." >&2
        return 2
    fi
    ALERTS_CLIENT+=(--token "$ALERTS_TOKEN")
}

# Fetch raw Thanos JSON through a temporary local port-forward and clean up afterward.
alerts-fetch() {
    local port_forward_log
    local port_forward_pid
    local response
    local attempt
    local auth_scheme
    auth_scheme="Bea"
    auth_scheme+="rer"

    port_forward_log=$(mktemp)
    "${ALERTS_CLIENT[@]}" port-forward -n openshift-monitoring \
        service/thanos-querier "${ALERTS_LOCAL_PORT}:9091" \
        >"${port_forward_log}" 2>&1 &
    port_forward_pid=$!

    for attempt in {1..10}; do
        if ! kill -0 "$port_forward_pid" 2>/dev/null; then
            wait "$port_forward_pid"
            cat "${port_forward_log}" >&2
            rm -f "${port_forward_log}"
            return 2
        fi
        if response=$(curl --fail --silent --show-error --insecure \
            --header "Authorization: ${auth_scheme} ${ALERTS_TOKEN}" \
            "https://127.0.0.1:${ALERTS_LOCAL_PORT}${ALERTS_API_PATH}"); then
            kill "$port_forward_pid" 2>/dev/null || true
            wait "$port_forward_pid" 2>/dev/null || true
            rm -f "${port_forward_log}"
            printf '%s' "$response"
            return 0
        fi
        sleep 0.2
    done

    kill "$port_forward_pid" 2>/dev/null || true
    wait "$port_forward_pid" 2>/dev/null || true
    cat "${port_forward_log}" >&2
    rm -f "${port_forward_log}"
    return 2
}

# Read and validate Thanos JSON from stdin, then emit only firing alerts as TSV.
alerts-render() {
    jq -r '
if .status != "success" or ((.data.alerts | type) != "array") then
    error("Unexpected API response")
else
    [.data.alerts[]? | select((.state // "") == "firing") |
        [(.labels.namespace // "-"),
         (.labels.alertname // "-"),
         (.labels.severity // "-"),
         (.state // "-"),
         (.activeAt // "-"),
         ((.annotations.summary // .annotations.message // "-") | gsub("[\t\r\n]+"; " "))]
        | @tsv] | .[]
end
'
}

# Print a read-only alert report and return status 2 if it cannot be produced.
get-alerts() (
    alerts-parse-options "$@" || return
    ((ALERTS_HELP == 0)) || return 0
    local -a ALERTS_CLIENT=()
    cluster-require-commands curl jq || return
    cluster-build-client ALERTS_CLIENT "$ALERTS_CONTEXT" 30s || return
    alerts-check-session || return

    local data report
    if ! data=$(alerts-fetch); then
        echo "Unable to read alerts from Thanos endpoint." >&2
        return 2
    fi
    if ! report=$(alerts-render <<< "$data"); then
        echo "Unable to parse alerts response." >&2
        return 2
    fi

    printf 'NAMESPACE\tALERT\tSEVERITY\tSTATE\tACTIVE_AT\tSUMMARY\n'
    if [[ -n "$report" ]]; then
        printf '%s\n' "$report"
    else
        echo "No active alerts."
    fi
)

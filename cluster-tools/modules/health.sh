#!/bin/bash

# Print health report options, defaults, and exit statuses.
health-usage() {
    cat <<'EOF'
Usage: arthealth [--client kubectl|oc] [-n namespace | -A] [--context context] [--minutes N] [--restarts N]

Read-only cluster health report. Defaults: all namespaces, last 60 minutes,
restart threshold 3. Node checks always cover the whole cluster.
Requires kubectl or oc, jq, and permission to list nodes, pods and events.

  -n, --namespace NAME  Check pods and events in one namespace
  -A, --all-namespaces  Check pods and events in all namespaces (default)
      --context NAME    Use a context without changing the current context
      --minutes N       Recent warning event window, in positive whole minutes
      --restarts N      Flag containers with at least N accumulated restarts
  -h, --help            Show help

Exit status: 0 no findings, 1 health findings, 2 usage/dependency/API error.
An API error means the report is incomplete, even if findings were printed.
EOF
}

# Set defaults, check required option values, and validate numeric thresholds.
health-parse-options() {
    HEALTH_MINUTES=60
    HEALTH_RESTARTS=3
    HEALTH_CONTEXT=""
    HEALTH_NAMESPACE=""
    HEALTH_ALL_NAMESPACES=1
    HEALTH_HELP=0
    while (($#)); do
        case "$1" in
            -h|--help) HEALTH_HELP=1; health-usage; return 0 ;;
            -A|--all-namespaces) HEALTH_ALL_NAMESPACES=1; shift ;;
            -n|--namespace|--context|--minutes|--restarts)
                if (($# < 2)) || [[ -z "$2" || "$2" == -* ]]; then
                    echo "Missing value for $1" >&2; return 2
                fi
                case "$1" in
                    -n|--namespace) HEALTH_NAMESPACE=$2; HEALTH_ALL_NAMESPACES=0 ;;
                    --context) HEALTH_CONTEXT=$2 ;;
                    --minutes) HEALTH_MINUTES=$2 ;;
                    --restarts) HEALTH_RESTARTS=$2 ;;
                esac
                shift 2 ;;
            *) echo "Unknown option: $1" >&2; health-usage >&2; return 2 ;;
        esac
    done
    if [[ ! "$HEALTH_MINUTES" =~ ^[1-9][0-9]*$ ||
          ! "$HEALTH_RESTARTS" =~ ^[1-9][0-9]*$ ]]; then
        echo "--minutes and --restarts must be positive integers." >&2; return 2
    fi
}

# Emit the jq expression for nodes that are not ready or have pressure or network issues.
health-node-jq-filter() {
    cat <<'EOF'
.items[] |
([.status.conditions[]? | select(.type == "Ready")][0].status // "Unknown") as $ready |
([.status.conditions[]? |
    select((.type == "MemoryPressure" or .type == "DiskPressure" or
            .type == "PIDPressure" or .type == "NetworkUnavailable") and .status == "True") |
    .type] | join(",")) as $pressure |
select($ready != "True" or $pressure != "") |
[.metadata.name, "Ready=" + $ready, "Pressure=" + $pressure] | @tsv
EOF
}

# Emit the jq expression for pod readiness and init or regular container restarts.
health-pod-jq-filter() {
    cat <<'EOF'
.items[] | . as $pod |
((.status.initContainerStatuses // []) + (.status.containerStatuses // [])) as $containers |
([$containers[] | select((.restartCount // 0) >= $threshold) |
    .name + "=" + (.restartCount | tostring)] | join(",")) as $restarted |
([$containers[] | .state.waiting.reason? // empty] | join(",")) as $waiting |
(.status.phase // "Unknown") as $phase |
([.status.conditions[]? | select(.type == "Ready")][0].status // "Unknown") as $ready |
select(($phase != "Succeeded" and ($phase != "Running" or $ready != "True")) or $restarted != "") |
[$pod.metadata.namespace, $pod.metadata.name, $phase,
 "Ready=" + $ready, "Waiting=" + $waiting, "Restarts=" + $restarted] | @tsv
EOF
}

# Emit the jq expression for warning events observed within the configured time window.
health-event-jq-filter() {
    cat <<'EOF'
.items[] | select(.type == "Warning") |
((.series.lastObservedTime // .lastTimestamp // .eventTime // .metadata.creationTimestamp) | timestamp) as $time |
select($time != null and $time >= (now - $minutes * 60)) |
[.metadata.namespace, (.involvedObject.kind // .regarding.kind // ""),
 (.involvedObject.name // .regarding.name // ""), .reason, .message] | @tsv
EOF
}

# Combine list validation and timestamp parsing with the selected resource filter.
health-jq-filter() {
    cat <<'EOF'
def timestamp:
    if type != "string" then null
    else sub("\\.[0-9]+Z$"; "Z") | fromdateiso8601? end;
if (.items | type) != "array" then error("Expected a Kubernetes list")
EOF
    case "$1" in
        nodes) printf '%s\n' "elif \$kind == \"nodes\" then"; health-node-jq-filter ;;
        pods) printf '%s\n' "elif \$kind == \"pods\" then"; health-pod-jq-filter ;;
        events) echo 'else'; health-event-jq-filter ;;
    esac
    echo 'end'
}

# Fetch nodes cluster-wide and pods or events in the requested namespace scope.
health-fetch-kind() {
    local kind=$1
    local -a query=(get "$kind" -o json)
    [[ "$kind" == nodes ]] || {
        if ((HEALTH_ALL_NAMESPACES)); then
            query+=(-A)
        else
            query+=(-n "$HEALTH_NAMESPACE")
        fi
    }
    "${HEALTH_CLIENT[@]}" "${query[@]}"
}

# Print one report section and record failures without stopping the remaining checks.
health-report-kind() {
    local kind=$1 data report filter
    printf '\n=== %s ===\n' "$kind"
    if ! data=$(health-fetch-kind "$kind"); then
        echo "Unable to list $kind; report incomplete." >&2
        HEALTH_ERRORS=1
        return
    fi
    filter=$(health-jq-filter "$kind")
    if ! report=$(jq -r --arg kind "$kind" --argjson threshold "$HEALTH_RESTARTS" \
        --argjson minutes "$HEALTH_MINUTES" "$filter" <<< "$data"); then
        echo "Unable to parse $kind; report incomplete." >&2
        HEALTH_ERRORS=1
        return
    fi
    if [[ -n "$report" ]]; then
        printf '%s\n' "$report"
        HEALTH_FINDINGS=1
    else
        echo "No findings."
    fi
}

# Run all read-only checks and return 0 for no findings, 1 for findings, or 2 for errors.
get-health() (
    health-parse-options "$@" || return
    ((HEALTH_HELP == 0)) || return 0
    local -a HEALTH_CLIENT=()
    cluster-require-commands jq || return
    cluster-build-client HEALTH_CLIENT "$HEALTH_CONTEXT" 30s || return

    local HEALTH_FINDINGS=0 HEALTH_ERRORS=0 kind
    for kind in nodes pods events; do
        health-report-kind "$kind"
    done
    ((HEALTH_ERRORS == 0)) || return 2
    return "$HEALTH_FINDINGS"
)

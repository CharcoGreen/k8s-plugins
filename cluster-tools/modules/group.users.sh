#!/bin/bash

declare -gA _groups

# Query OpenShift group names and store the result in _groups.
get_groups() {
    local client CLUSTER_CLIENT_POLICY=oc
    client=$(cluster-select-client) || return
    _groups=$("$client" get groups -o jsonpath='{.items[*].metadata.name}')
}

# Print user names and full names for each requested OpenShift group with members.
get_users_by_groups() {
    local client group_list group members
    local -a groups=() users=()

    if [[ "${1:-}" == -h || "${1:-}" == --help ]]; then
        echo 'Usage: oc-artusers [--client oc] GROUP [GROUP ...]'
        return 0
    fi
    [[ "${1:-}" != -- ]] || shift
    group_list="$*"
    read -r -a groups <<< "${group_list//$'\n'/ }"
    if ((${#groups[@]} == 0)); then
        echo 'Usage: oc-artusers [--client oc] GROUP [GROUP ...]' >&2
        return 2
    fi
    client=$(cluster-select-client) || return

    for group in "${groups[@]}"; do
        members=$("$client" get groups -o jsonpath='{.users[*]}' -- "$group") || return
        read -r -a users <<< "$members"
        if ((${#users[@]})); then
            printf 'GROUP %s\n' "$group"
            "$client" get user -o custom-columns=NAME:.metadata.name,FULLNAME:.fullName -- "${users[@]}" || return
        fi
    done
}

#!/bin/bash

# shellcheck source=/dev/null
source "$(dirname "${BASH_SOURCE[0]}")/cluster-tools-bootstrap.sh" || exit 2
cluster-entrypoint group.users.sh oc get_users_by_groups "$@"

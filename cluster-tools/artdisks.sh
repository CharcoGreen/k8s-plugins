#!/bin/bash

# shellcheck source=/dev/null
source "$(dirname "${BASH_SOURCE[0]}")/cluster-tools-bootstrap.sh" || exit 2
cluster-entrypoint artgetdisks.sh portable get-csi-disks-count "$@"

#!/bin/bash

# Load the shared client helpers and a module from the source or installed layout.
cluster-load-module() {
    local module=$1 base_dir modules_dir
    base_dir=$(readlink -f "$(dirname "${BASH_SOURCE[0]}")") || return 2
    modules_dir="$base_dir/art-modules"
    [[ -d "$modules_dir" ]] || modules_dir="$base_dir/modules"

    # shellcheck source=/dev/null
    source "$modules_dir/client.sh" || return 2
    # shellcheck source=/dev/null
    source "$modules_dir/$module" || return 2
}

# Load a module and dispatch its handler with the declared client policy.
cluster-entrypoint() {
    local module=$1
    shift
    cluster-load-module "$module" || return
    cluster-run "$@"
}

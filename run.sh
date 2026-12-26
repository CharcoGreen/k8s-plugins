#!/bin/bash

REPO_DIR=$(readlink -f "$(dirname "${BASH_SOURCE[0]}")")
SOURCE_DIR="${REPO_DIR}/cluster-tools"
PORTABLE_PLUGINS=(artresources artdisks arthealth)
OPENSHIFT_PLUGINS=(artusers artalerts)

# Install function
install () {

    local plugin bin_dir="${HOME}/.local/bin" bashrc="${HOME}/.bashrc"

    echo "Installing Cluster Tools..."
    mkdir -p "${bin_dir}/art-modules" || return
    command install -m 644 "${SOURCE_DIR}/cluster-tools-bootstrap.sh" "${bin_dir}/cluster-tools-bootstrap.sh" || return
    cp -R "${SOURCE_DIR}/modules/." "${bin_dir}/art-modules/" || return

    for plugin in "${PORTABLE_PLUGINS[@]}" "${OPENSHIFT_PLUGINS[@]}"; do
        command install -m 755 "${SOURCE_DIR}/${plugin}.sh" "${bin_dir}/oc-${plugin}" || return
    done

    for plugin in "${PORTABLE_PLUGINS[@]}"; do
        command install -m 755 "${SOURCE_DIR}/${plugin}.sh" "${bin_dir}/kubectl-${plugin}" || return
    done

    if [[ ! -f "${bashrc}" ]] || ! grep -Fxq -e '# Added by cluster-tools' -e '# Added by ocp-tools' "${bashrc}"; then
        printf '%s\n' '# Added by cluster-tools' 'export PATH=${HOME}/.local/bin:${PATH}' >> "${bashrc}" || return
    fi
    echo "Installation complete. Please restart your terminal or run 'source ~/.bashrc' to update your PATH."
}

# Uninstall function
uninstall () {

    local plugin bin_dir="${HOME}/.local/bin"

    echo "Uninstalling Cluster Tools..."
    if [[ -f "${HOME}/.bashrc" ]]; then
        sed -i -e '/^# Added by cluster-tools$/,+1d' -e '/^# Added by ocp-tools$/,+1d' "${HOME}/.bashrc" || return
    fi

    for plugin in "${PORTABLE_PLUGINS[@]}" "${OPENSHIFT_PLUGINS[@]}"; do
        rm -f "${bin_dir}/oc-${plugin}" || return
    done

    for plugin in "${PORTABLE_PLUGINS[@]}"; do
        rm -f "${bin_dir}/kubectl-${plugin}" || return
    done
    # Remove the retired context plugin from older installations.
    rm -f "${bin_dir}/oc-artconnect" "${bin_dir}/kubectl-artconnect" || return
    rm -f "${bin_dir}/cluster-tools-bootstrap.sh" || return
    rm -rf "${bin_dir}/art-modules" || return
    echo "Uninstallation complete. Please restart your terminal or run 'source ~/.bashrc' to update your PATH."
}

# Entrypoint of the script
run(){

    getopts "iu" opt
    case $opt in
        i) install
            ;;
        u) uninstall
            ;;
        *) echo "Usage: $0 -i (install) | -u (uninstall)"
            ;;
    esac
    shift $((OPTIND -1))

}

run "${@}"

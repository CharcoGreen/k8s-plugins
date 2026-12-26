# Cluster Tools

Cluster Tools is a collection of command-line utilities for inspecting Kubernetes and OpenShift clusters. It reports pod resource requests and limits, counts CSI volume attachments by node, and summarizes cluster health. On OpenShift, it can also list users by group and show firing alerts from Thanos.

| Task | Kubernetes or OpenShift | OpenShift with `oc` |
| --- | --- | --- |
| Show pod resource requests and limits | `kubectl artresources` | `oc-artresources` |
| Count CSI volume attachments | `kubectl artdisks` | `oc-artdisks` |
| Generate a cluster health report | `kubectl arthealth` | `oc-arthealth` |
| List users in OpenShift groups | — | `oc-artusers` |
| Show firing OpenShift alerts | — | `oc-artalerts` |

The first three tools work with either client when the cluster supports the required APIs and your account has access. None of the tools logs in for you or switches your active kubeconfig context.

## Requirements

- Bash and standard GNU command-line tools. The installer uses utilities such as `readlink -f`, `install`, and `sed -i`. `make` is optional.
- `kubectl` or `oc` on your `PATH`, plus a kubeconfig context with valid credentials and permission to read the resources you want to inspect.
- `jq` for health reports and alerts, and `curl` for alerts. Neither is needed to install the tools or to run resources, disks, or users.

## Install and uninstall

From the repository root:

```sh
make install
# Or, without make:
bash run.sh -i
```

The installer places the commands and their shared files in `~/.local/bin`. It adds that directory to `PATH` in `~/.bashrc` if the installer has not already added it. Open a new Bash session or run `source ~/.bashrc`, then check the installation:

```sh
kubectl plugin list
kubectl arthealth -h
oc-artalerts -h
```

To uninstall from the repository root, run `make uninstall` or `bash run.sh -u`. This removes the installed commands, shared files, and the `PATH` line managed by the installer. It does not change your kubeconfig.

## Choose a client and context

The portable tools choose their client in this order:

1. An explicit `--client kubectl` or `--client oc` option.
2. The `CLUSTER_TOOLS_CLIENT` environment variable.
3. The installed executable's prefix: `kubectl-` or `oc-`.
4. When running a source script directly, `kubectl` if installed, otherwise `oc`.

For example:

```sh
kubectl artresources -n demo                        # Uses kubectl by default
oc-artresources -n demo                             # Uses oc by default
kubectl artresources --client oc -n demo            # Uses oc explicitly
CLUSTER_TOOLS_CLIENT=oc kubectl artdisks -o csv      # Uses oc for this invocation
bash cluster-tools/arthealth.sh --client kubectl -A # Runs without installing
```

On OpenShift versions that discover `kubectl-` plugins, `oc artresources --client oc -n demo` also works. Discovery does not select the internal client: without `--client oc` or an environment override, that invocation finds `kubectl-artresources` and defaults to `kubectl`. The direct `oc-art*` executables avoid this ambiguity.

If the selected client is missing or an API request fails, the tool does not retry using another client. `oc-artusers` and `oc-artalerts` always use `oc`; they ignore the portable default and reject `--client kubectl`.

The tools follow the selected client's kubeconfig and `KUBECONFIG` settings. Health and alerts support `--context NAME` to target a different context for one invocation. The other tools use the active context. To change it yourself, use `kubectl config use-context NAME` or `oc config use-context NAME`.

## Commands

### Pod resources: `artresources`

Show a table with pod and container names, CPU and memory requests and limits, pod phase, and the assigned node. These are **configured requests and limits**, not live usage metrics. The tool lists pods in the current namespace by default; `-n` selects a different namespace. Your account needs permission to list pods there.

```sh
kubectl artresources
kubectl artresources -n demo
oc-artresources -n my-project
```

### CSI disk counts: `artdisks`

Count Kubernetes `VolumeAttachment` records for a CSI driver, grouped by node. The default driver is `disk.csi.azure.com`. The report includes nodes with zero matches and a grand total. It counts matching records, not only those whose attachment status is `attached`, and does not measure storage usage. Your account needs permission to list nodes and `volumeattachments.storage.k8s.io`.

| Option | Meaning |
| --- | --- |
| `-d DRIVER` | CSI driver to match. Defaults to `disk.csi.azure.com`. |
| `-l SELECTOR` | Restrict the report to nodes matching a Kubernetes label selector. |
| `-o table\|csv` | Output format. Defaults to `table`. |

```sh
kubectl artdisks
kubectl artdisks -d disk.csi.azure.com -l 'pool=workers' -o csv
oc-artdisks -o table
```

### Cluster health: `arthealth`

Report nodes that are not ready or have pressure or network issues, pod readiness and container restarts, and recent warning events. Nodes are always checked cluster-wide. Pods and events span all namespaces by default. Your account needs permission to list nodes, pods, and events in the requested scope.

| Option | Meaning |
| --- | --- |
| `-n NAME`, `--namespace NAME` | Check pods and events in one namespace. |
| `-A`, `--all-namespaces` | Check pods and events across all namespaces. This is the default. |
| `--context NAME` | Use a context without changing the active one. |
| `--minutes N` | Warning event window in minutes. Defaults to `60`. |
| `--restarts N` | Flag containers with at least this many accumulated restarts. Defaults to `3`. |

```sh
kubectl arthealth
kubectl arthealth --context staging -A
oc-arthealth -n my-project --minutes 30 --restarts 5
```

Restart counts are cumulative counters, not counts within the warning event window. Completed pods are excluded from readiness findings, but their containers can still exceed the restart threshold. Findings are printed as tab-separated rows; sections without findings display `No findings.`

| Exit status | Meaning |
| --- | --- |
| `0` | No findings. |
| `1` | At least one finding. |
| `2` | Invalid arguments, a missing dependency, or an authentication, API, or parsing error. If a resource query fails, the remaining checks still run and the report is incomplete. |

### OpenShift group members: `oc-artusers`

Show names and full names for members of one or more OpenShift groups. This reads OpenShift `Group` and `User` resources; it does not list Kubernetes RBAC subjects or modify membership. Your `oc` session must have permission to read the requested groups and users.

```sh
oc-artusers developers
oc-artusers developers platform-admins
```

### Firing OpenShift alerts: `oc-artalerts`

List firing alerts from the OpenShift monitoring stack as tab-separated rows with namespace, alert name, severity, state, activation time, and summary. Pending alerts are excluded. The command needs an authenticated `oc` session, `curl`, `jq`, permission to port-forward in `openshift-monitoring`, and access to the `thanos-querier` alerts endpoint.

```sh
oc-artalerts
oc-artalerts --context staging
ARTALERTS_LOCAL_PORT=18444 oc-artalerts
```

The command opens a temporary loopback HTTPS port-forward to `thanos-querier` and authenticates the request with the current `oc` session token. The default local port is `18443`; set `ARTALERTS_LOCAL_PORT` if that port is in use. The HTTPS request through the local tunnel skips certificate verification.

## Development and tests

Command entry points are in [`cluster-tools/`](cluster-tools/); implementations and shared client helpers are in [`cluster-tools/modules/`](cluster-tools/modules/). Prefer `-o jsonpath` for extracting fields from `kubectl` or `oc`, and `-o custom-columns` for simple display tables. Keep `jq` as a module-specific dependency for more complex transformations, such as the health report, or for external JSON responses, such as Thanos alerts.

Run the test suite with Python 3 and `jq`:

```sh
python3 -m unittest discover -s cluster-tools/tests -v
```

The tests simulate CLI and HTTP responses and do not require a live cluster. Live validation against both Kubernetes and OpenShift is still pending.

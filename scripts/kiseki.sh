#!/usr/bin/env bash
set -euo pipefail

# kiseki: spawn and destroy Kubernetes dev environments

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"

source "$SCRIPT_DIR/kiseki.d/lib.sh"
source "$SCRIPT_DIR/kiseki.d/create.sh"
source "$SCRIPT_DIR/kiseki.d/manage.sh"
source "$SCRIPT_DIR/kiseki.d/proxy.sh"
source "$SCRIPT_DIR/kiseki.d/example.sh"

cmd_help() {
  local topic="${1:-}"
  case "$topic" in
  "" | all)
    cat <<'EOF'
kiseki: Kubernetes dev environment manager

Usage: kiseki <command> [options]
       kiseki <command> --help     Help for one command
       kiseki help [<command>]

Commands:
  create [<name>] [options]   Create a new dev environment
  list [--json]               List all active environments
  ssh <name> [args]           Connect to an environment (LoadBalancer or port-forward)
  ssh-config [--write]        Print (or install) SSH config for ssh-riding tools
  destroy <name> [-f]         Destroy an environment
  example [--output FILE]     Print the sidecar values example, or write it
  completion zsh              Print the zsh completion script
  proxy <alias>               Proxy SSH traffic (internal)
  help [<command>]            Show this help message, or one command's

Create options:
  --cpu N             CPU cores (default: prompt then 4)
  --memory SIZE       Memory (default: prompt then 8Gi)
  --gpu N             Request N NVIDIA GPUs (default: 0)
  --ssh-key PATH      Extra trusted public key, repeatable (an env key is generated and kept in the cluster)
  --context CTX       Kubernetes context
  --address HOST      Publish an Ingress for HOST; requires --port
  --port PORT         Container port the app listens on; requires --address
  --container SPEC    Sidecar in the pod, repeatable:
                      name=IMAGE[:TAG][,port=N][,env=KEY=VALUE]
  --docker            Add a docker:dind sidecar and set DOCKER_HOST
  --ptrace            Grant CAP_SYS_PTRACE for gdb/delve/strace
                      (labels the namespace enforce=privileged)
  --persistence       Persist /root on a PVC (default 10Gi)
  --persistence-size SIZE
                      PVC size, implies --persistence (e.g. 20Gi)
  --storage-class CLASS
                      StorageClass for the PVC, implies --persistence
  --set KEY=VALUE     Helm value override, repeatable (e.g. image.tag=43)
  -f, --values FILE   Helm values file, repeatable
  --json              Print one JSON object on stdout, progress on stderr
  --no-check          Skip SSH connectivity check

Destroy options:
  -f                  Force destroy without confirmation

Examples:
  kiseki create my-env --cpu 2 --memory 4Gi
  kiseki create web --address app.dev-k8s.srv.example.com --port 3000
  kiseki create api --container redis=redis:7-alpine,port=6379 --container pg=postgres:17,env=POSTGRES_PASSWORD=secret
  kiseki example > extraSVC.yaml      # sidecars with volumes and an init container
  kiseki create api -f extraSVC.yaml
  kiseki create build --docker --persistence --set storage.size=20Gi
  kiseki list --json
  kiseki destroy my-env -f
EOF
    ;;
  create)
    cat <<'EOF'
Usage: kiseki create [<name>] [options]

Create an environment: a namespace kiseki-<name> holding one pod (sshd, your
dotfiles, docker and sidecars as asked) and its SSH LoadBalancer Service.

Options:
  --cpu N             CPU cores (default: prompt then 4)
  --memory SIZE       Memory (default: prompt then 8Gi)
  --gpu N             Request N NVIDIA GPUs (default: 0)
  --ssh-key PATH      Extra trusted public key, repeatable (an env key is generated and kept in the cluster)
  --context CTX       Kubernetes context
  --address HOST      Publish an Ingress for HOST; requires --port
  --port PORT         Container port the app listens on; requires --address
  --container SPEC    Sidecar in the pod, repeatable:
                      name=IMAGE[:TAG][,port=N][,env=KEY=VALUE]
  --docker            Add a docker:dind sidecar and set DOCKER_HOST
  --ptrace            Grant CAP_SYS_PTRACE for gdb/delve/strace
                      (labels the namespace enforce=privileged)
  --persistence       Persist /root on a PVC (default 10Gi)
  --persistence-size SIZE
                      PVC size, implies --persistence (e.g. 20Gi)
  --storage-class CLASS
                      StorageClass for the PVC, implies --persistence
  --set KEY=VALUE     Helm value override, repeatable (e.g. image.tag=43)
  -f, --values FILE   Helm values file, repeatable
  --json              Print one JSON object on stdout, progress on stderr
  --no-check          Skip SSH connectivity check
  -h, --help          Show this help

Environment: KISEKI_NO_HERDR=1 skips the herdr-core machine add/rm even when hc
is on PATH.

Examples:
  kiseki create my-env --cpu 2 --memory 4Gi
  kiseki create web --address app.dev-k8s.srv.example.com --port 3000
  kiseki create api --container redis=redis:7-alpine,port=6379
  kiseki create build --docker --persistence --set storage.size=20Gi
EOF
    ;;
  list)
    cat <<'EOF'
Usage: kiseki list [--json]

List environments: every kiseki-* namespace in every kubeconfig context, with
its context, LoadBalancer address and phase. --json prints one JSON document.
EOF
    ;;
  ssh)
    cat <<'EOF'
Usage: kiseki ssh <name> [ssh args...]

Connect to an environment: straight to its SSH LoadBalancer address when it has
one, otherwise through a port-forward, using the environment's own key (fetched
from its namespace and cached in the local state dir). Everything after the name
goes to ssh, so `kiseki ssh demo hostname` runs one command.
EOF
    ;;
  ssh-config)
    cat <<'EOF'
Usage: kiseki ssh-config [--write]

Print Host kiseki-<name> blocks for tools that ride on ssh (herdr-core, scp,
sftp, VS Code Remote-SSH), each with the environment's cluster-stored key as
IdentityFile (fetched into the local state dir). --write installs them in
~/.ssh/config.d/kiseki and, when herdr-core's hc is on PATH, adds every
environment missing from herdr (hc machine add ... --install).
KISEKI_NO_HERDR=1 turns the herdr step off.

Agent forwarding is off by default (herdr-core keeps its machine line open,
so ForwardAgent would expose all your agent keys in the env the whole time).
Forward one session explicitly with `ssh -A kiseki-<name>`: the env's
~/.ssh/agent.sock makes that forwarded agent usable from herdr panes while
the session is open. KISEKI_FORWARD_AGENT=1 puts ForwardAgent yes in the
blocks and `kiseki ssh`.
EOF
    ;;
  destroy)
    cat <<'EOF'
Usage: kiseki destroy <name> [-f]

Uninstall the release and delete the namespace. Asks for confirmation unless -f
is given. When herdr-core's hc is on PATH the herdr machine is forgotten too.
EOF
    ;;
  example)
    cat <<'EOF'
Usage: kiseki example [--output FILE]

Print the sidecar values example (extraContainers, volumes, init containers), or
write it to FILE (-o works too) and check that it renders against the chart.
EOF
    ;;
  completion)
    cat <<'EOF'
Usage: kiseki completion zsh

Print the zsh completion script. Load it after compinit, e.g. in ~/.zshrc:

  eval "$(kiseki completion zsh)"

or save the output as _kiseki in a directory on your fpath.
EOF
    ;;
  proxy)
    cat <<'EOF'
Usage: kiseki proxy <alias>   (internal)

Proxy ssh traffic for environments on the old port-forward transport.
EOF
    ;;
  *)
    err "No help for '$topic'"
    cmd_help
    return 1
    ;;
  esac
}

cmd_completion() {
  case "${1:-}" in
  zsh)
    cat "$SCRIPT_DIR/completions/_kiseki"
    ;;
  *)
    die "Usage: kiseki completion zsh"
    ;;
  esac
}

# ---- main ----

main() {
  local cmd="${1:-help}"
  shift || true

  # `kiseki <command> --help` and -h mean the command's own help, not an
  # unknown-flag error. (`kiseki ssh <name> --help` passes --help on to ssh.)
  case "$cmd" in
  help | -h | --help) ;;
  *)
    if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
      cmd_help "$cmd"
      return 0
    fi
    ;;
  esac

  case "$cmd" in
  create) cmd_create "$@" ;;
  list) cmd_list "$@" ;;
  ssh) cmd_ssh "$@" ;;
  ssh-config) cmd_ssh_config "$@" ;;
  destroy) cmd_destroy "$@" ;;
  example) cmd_example "$@" ;;
  completion) cmd_completion "$@" ;;
  proxy) cmd_proxy "$@" ;;
  help | -h | --help) cmd_help "${1:-}" ;;
  *)
    err "Unknown command: $cmd"
    cmd_help
    exit 1
    ;;
  esac
}

main "$@"

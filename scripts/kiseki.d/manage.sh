# kiseki: list and destroy subcommands (sourced by kiseki.sh)

# Print one word describing the environment's pod: a phase, "no pods", or
# "unreachable" when the context cannot be queried.
env_phase() {
  local ctx="$1" ns="$2" pods
  if pods="$(kubectl --context "$ctx" get pods -l "app.kubernetes.io/instance=$ns" -n "$ns" \
    -o jsonpath='{range .items[*]}{.metadata.name}={.status.phase}{"\n"}{end}' 2>/dev/null)"; then
    if [[ -n "$pods" ]]; then
      printf '%s\n' "$pods" | head -1 | cut -d= -f2
    else
      printf 'no pods\n'
    fi
  else
    printf 'unreachable\n'
  fi
}

cmd_list() {
  require_cmd kubectl

  local json=0
  while [[ $# -gt 0 ]]; do
    case "$1" in
    --json)
      json=1
      shift
      ;;
    -*) die "Unknown flag: $1" ;;
    *) die "Unexpected argument: $1" ;;
    esac
  done
  JSON_MODE="$json"

  # One row per environment, assembled from two sources: local state (which
  # carries the port-forward fallback's port) and the cluster itself — a
  # namespace named kiseki-* in any context is an environment, state or not,
  # so a machine that has only the CLI and a kubeconfig lists environments it
  # never created. Row fields are joined with \x1f (unit separator — not IFS
  # whitespace, so empty fields survive `read`, and it cannot occur in a
  # context, URL, hostname or phase word): name, context, port, address,
  # phase, url.
  local rows=() sorted=() line d name ctx port addr url phase ns c n r known live_addr
  local saved_kubeconfig="${KUBECONFIG:-}"

  if [[ -d "$STATE_ROOT" ]]; then
    for d in "$STATE_ROOT"/*/; do
      [[ -d "$d" ]] || continue
      name="$(basename "$d")"
      [[ "$name" =~ ^[a-z0-9]([a-z0-9-]{0,28}[a-z0-9])?$ ]] || continue
      ctx="$(cat "$d/context" 2>/dev/null || true)"
      [[ -n "$ctx" ]] || continue # an interrupted create, not an environment
      port="$(cat "$d/port" 2>/dev/null || true)"
      addr="$(cat "$d/address" 2>/dev/null || true)"
      [[ -n "$port$addr" ]] || continue
      url="$(cat "$d/url" 2>/dev/null || true)"
      apply_env_kubeconfig "$d"
      ns="kiseki-$name"
      phase="$(env_phase "$ctx" "$ns")"
      # The Service is the live record of the endpoint: an env upgraded to the
      # LoadBalancer chart gains an address, and a reassigned one stays current.
      live_addr="$(env_ssh_address "$ctx" "$ns")"
      [[ -n "$live_addr" ]] && addr="$live_addr"
      rows+=("$name"$'\x1f'"$ctx"$'\x1f'"${port:-0}"$'\x1f'"$addr"$'\x1f'"$phase"$'\x1f'"$url")
    done
  fi

  # Back to the caller's kubeconfig before asking the cluster for discovery.
  if [[ -n "$saved_kubeconfig" ]]; then
    export KUBECONFIG="$saved_kubeconfig"
  else
    unset KUBECONFIG 2>/dev/null || true
  fi

  while read -r c n; do
    [[ -n "$c" ]] || continue
    known=0
    for r in "${rows[@]:-}"; do
      case "$r" in
      "$n"$'\x1f'"$c"$'\x1f'*)
        known=1
        break
        ;;
      esac
    done
    [[ "$known" -eq 1 ]] && continue
    local row
    row="$n"$'\x1f'"$c"$'\x1f'"0"$'\x1f'"$(env_ssh_address "$c" "kiseki-$n")"$'\x1f'"$(env_phase "$c" "kiseki-$n")"$'\x1f'""
    rows+=("$row")
  done < <(discover_envs)

  if [[ ${#rows[@]} -gt 0 ]]; then
    while IFS= read -r line; do
      sorted+=("$line")
    done < <(printf '%s\n' "${rows[@]}" | sort -t$'\x1f' -k1,1)
    rows=("${sorted[@]}")
  fi

  if [[ ${#rows[@]} -eq 0 ]]; then
    if [[ "$json" -eq 1 ]]; then
      printf '[]\n'
    else
      printf 'No environments found.\n'
    fi
    return 0
  fi

  if [[ "$json" -eq 0 ]]; then
    printf '%-20s %-25s %-8s %-16s %-20s %-12s %s\n' NAME CONTEXT PORT ADDRESS NAMESPACE PHASE URL
    printf '%s\n' "$(printf '%.0s-' {1..120})"
  else
    printf '['
  fi

  local first=1
  for r in "${rows[@]}"; do
    IFS=$'\x1f' read -r name ctx port addr phase url <<<"$r"
    ns="kiseki-$name"
    if [[ "$json" -eq 1 ]]; then
      [[ "$first" -eq 1 ]] || printf ','
      first=0
      printf '{"name":%s,"context":%s,"port":%s,"address":%s,"namespace":%s,"phase":%s,"url":%s}' \
        "$(json_str "$name")" "$(json_str "$ctx")" "$port" "$(json_str "$addr")" \
        "$(json_str "$ns")" "$(json_str "$phase")" "$(json_str "$url")"
    else
      printf '%-20s %-25s %-8s %-16s %-20s %-12s %s\n' \
        "$name" "$ctx" "$port" "$addr" "$ns" "$phase" "$url"
    fi
  done

  [[ "$json" -eq 1 ]] && printf ']\n'
  return 0
}

# One "name<US>context<US>address" line per known environment — the union of
# local state and namespaces discovered across the kubeconfig's contexts, with
# the address read live from the env's ssh Service (empty when it has none).
# US (\x1f) is the separator: not IFS whitespace, so an empty address survives
# `read`, and it cannot appear in a name, context or hostname.
collect_endpoints() {
  local saved_kubeconfig="${KUBECONFIG:-}" d name ctx addr c n known r live_addr
  local rows=()

  if [[ -d "$STATE_ROOT" ]]; then
    for d in "$STATE_ROOT"/*/; do
      [[ -d "$d" ]] || continue
      name="$(basename "$d")"
      [[ "$name" =~ ^[a-z0-9]([a-z0-9-]{0,28}[a-z0-9])?$ ]] || continue
      ctx="$(cat "$d/context" 2>/dev/null || true)"
      [[ -n "$ctx" ]] || continue
      apply_env_kubeconfig "$d"
      live_addr="$(env_ssh_address "$ctx" "kiseki-$name")"
      [[ -n "$live_addr" ]] || live_addr="$(cat "$d/address" 2>/dev/null || true)"
      rows+=("$name"$'\x1f'"$ctx"$'\x1f'"$live_addr")
    done
  fi

  if [[ -n "$saved_kubeconfig" ]]; then
    export KUBECONFIG="$saved_kubeconfig"
  else
    unset KUBECONFIG 2>/dev/null || true
  fi

  while read -r c n; do
    [[ -n "$c" ]] || continue
    known=0
    for r in "${rows[@]:-}"; do
      case "$r" in
      "$n"$'\x1f'"$c"$'\x1f'*)
        known=1
        break
        ;;
      esac
    done
    [[ "$known" -eq 1 ]] && continue
    rows+=("$n"$'\x1f'"$c"$'\x1f'"$(env_ssh_address "$c" "kiseki-$n")")
  done < <(discover_envs)

  if [[ ${#rows[@]} -gt 0 ]]; then
    printf '%s\n' "${rows[@]}" | sort -t$'\x1f' -k1,1
  fi
}

# kiseki ssh-config [--write] — the SSH config other tools need: a Host block
# per known environment, so anything that shells out to `ssh kiseki-<name>`
# (herdr-core, VS Code Remote-SSH, sftp, scp) reaches the same room the CLI
# does. Printed to stdout by default; --write installs it as the managed file
# ~/.ssh/config.d/kiseki (and makes sure ~/.ssh/config includes it). A
# LoadBalancer env gets HostName/HostKeyAlias; one without an address gets a
# `ProxyCommand <this script> proxy` that works from any machine with a
# kubeconfig.
cmd_ssh_config() {
  local write=0
  while [[ $# -gt 0 ]]; do
    case "$1" in
    --write)
      write=1
      shift
      ;;
    -*) die "Unknown flag: $1" ;;
    *) die "Unexpected argument: $1" ;;
    esac
  done
  require_cmd kubectl

  local self name ctx addr out="" names="" n=0
  self="$(readlink -f "$0")"
  while IFS=$'\x1f' read -r name ctx addr; do
    [[ -n "$name" ]] || continue
    n=$((n + 1))
    names+=" $name"
    local client_key=""
    client_key="$(env_client_key_fetch "$ctx" "kiseki-$name" "$name" 2>/dev/null || true)"
    out+=$'\n'
    out+="# >>> kiseki $name >>>"$'\n'
    out+="Host kiseki-$name"$'\n'
    out+="    User root"$'\n'
    if [[ -n "$addr" ]]; then
      out+="    HostName $addr"$'\n'
      out+="    HostKeyAlias kiseki-$name"$'\n'
    else
      out+="    ProxyCommand $self proxy kiseki-$name"$'\n'
    fi
    if [[ -n "$client_key" ]]; then
      out+="    IdentityFile $client_key"$'\n'
      out+="    IdentitiesOnly yes"$'\n'
    fi
    # Off by default: herdr-core keeps its machine line open while it runs, so
    # ForwardAgent here would hand every pane in the env all keys in your agent
    # for as long as herdr is connected. Opt in with KISEKI_FORWARD_AGENT=1, or
    # forward one explicit `ssh -A kiseki-<name>` session (the env's
    # ~/.ssh/rc + stable path reach panes while that session lives).
    if [[ "${KISEKI_FORWARD_AGENT:-0}" == "1" ]]; then
      out+="    ForwardAgent yes"$'\n'
    fi
    out+="    StrictHostKeyChecking no"$'\n'
    out+="    UserKnownHostsFile /dev/null"$'\n'
    out+="    GlobalKnownHostsFile /dev/null"$'\n'
    out+="    CheckHostIP no"$'\n'
    out+="    ServerAliveInterval 30"$'\n'
    out+="    ServerAliveCountMax 3"$'\n'
    out+="    LogLevel ERROR"$'\n'
    out+="# <<< kiseki $name <<<"$'\n'
  done < <(collect_endpoints)

  if [[ "$write" -eq 0 ]]; then
    printf '%s' "$out"
    return 0
  fi

  if [[ "$n" -eq 0 ]]; then
    rm -f "$MANAGED_SSH"
    printf 'kiseki: no environments; removed %s\n' "$MANAGED_SSH"
    return 0
  fi
  ensure_ssh_config
  local tmp
  tmp="$(mktemp)"
  printf '%s' "$out" >"$tmp"
  install -m 0644 "$tmp" "$MANAGED_SSH"
  rm -f "$tmp"
  printf 'kiseki: wrote %s (%s environment%s)\n' "$MANAGED_SSH" "$n" "$([[ "$n" -eq 1 ]] && echo "" || echo "s")"
  herdr_machine_sync "$names"
}

# kiseki ssh <name> [ssh-args...] — connect to an environment without needing
# local state or an SSH Host block. The context comes from state when there is
# one, otherwise the namespace is looked up in every context of the current
# kubeconfig. The transport follows the Service: a LoadBalancer address means a
# direct connection; with none (kind) the connection is bridged through
# `kiseki proxy`, which resolves the context and tunnel itself when this
# machine has no state for the environment.
cmd_ssh() {
  local target="${1:-}"
  if [[ -z "$target" ]]; then
    die "Usage: kiseki ssh <name> [ssh args...]"
  fi
  require_cmd kubectl
  shift || true
  local name="${target#kiseki-}"
  # The name becomes a path under the state root and a namespace suffix; the
  # same rule create enforces keeps "../x" and the like out.
  [[ "$name" =~ ^[a-z0-9]([a-z0-9-]{0,28}[a-z0-9])?$ ]] || die "Invalid environment name '$name'"
  local dir="$STATE_ROOT/$name"
  local ns="kiseki-$name"
  local ctx=""

  if [[ -d "$dir" ]]; then
    ctx="$(cat "$dir/context" 2>/dev/null || true)"
    apply_env_kubeconfig "$dir"
  fi
  if [[ -z "$ctx" ]]; then
    local c
    while IFS= read -r c; do
      [[ -n "$c" ]] || continue
      if kubectl --context "$c" get namespace "$ns" >/dev/null 2>&1; then
        ctx="$c"
        break
      fi
    done < <(kubectl config get-contexts -o name 2>/dev/null || true)
    [[ -n "$ctx" ]] || die "No environment named '$name': no local state and no namespace $ns in any kubeconfig context"
  fi

  local opts=(
    -o StrictHostKeyChecking=no
    -o UserKnownHostsFile=/dev/null
    -o GlobalKnownHostsFile=/dev/null
    -o CheckHostIP=no
    -o ServerAliveInterval=30
    -o ServerAliveCountMax=3
    -o LogLevel=ERROR
    -l root
  )
  local client_key
  if client_key="$(env_client_key_fetch "$ctx" "$ns" "$name" 2>/dev/null)"; then
    opts+=(-i "$client_key" -o IdentitiesOnly=yes)
  fi
  if [[ "${KISEKI_FORWARD_AGENT:-0}" == "1" ]]; then
    opts+=(-o ForwardAgent=yes)
  fi

  local addr
  addr="$(env_ssh_address "$ctx" "$ns")"
  if [[ -n "$addr" ]]; then
    exec ssh "${opts[@]}" -o HostKeyAlias="kiseki-$name" "$addr" "$@"
  fi

  local self
  self="$(readlink -f "$0")"
  # No LoadBalancer address (kind, an old chart): bridge over a port-forward.
  # The proxy resolves the context and the tunnel itself when this machine has
  # no state for the environment.
  exec ssh "${opts[@]}" -o HostKeyAlias="kiseki-$name" \
    -o ProxyCommand="$self proxy kiseki-$name" "$name" "$@"
}

cmd_destroy() {
  require_cmd kubectl
  require_cmd helm

  local name=""
  local force=0

  while [[ $# -gt 0 ]]; do
    case "$1" in
    -f)
      force=1
      shift
      ;;
    -*) die "Unknown flag: $1" ;;
    *)
      if [[ -n "$name" ]]; then
        die "Multiple names specified"
      fi
      name="$1"
      shift
      ;;
    esac
  done

  if [[ -z "$name" ]]; then
    die "Name is required"
  fi

  local dir="$STATE_ROOT/$name"
  local ns="kiseki-$name"
  local ctx=""

  # A state dir may hold only a cached SSH key (`ssh-config` fetched it for an
  # env created elsewhere), so the context file is not guaranteed. Fall back to
  # scanning contexts for the namespace, then to the current context.
  if [[ -f "$dir/context" ]]; then
    ctx="$(cat "$dir/context" 2>/dev/null || true)"
    apply_env_kubeconfig "$dir"
  fi
  if [[ -z "$ctx" ]]; then
    local c
    while IFS= read -r c; do
      [[ -n "$c" ]] || continue
      if kubectl --context "$c" get namespace "$ns" >/dev/null 2>&1; then
        ctx="$c"
        break
      fi
    done < <(kubectl config get-contexts -o name 2>/dev/null || true)
  fi
  if [[ -z "$ctx" ]]; then
    ctx="$(kubectl config current-context 2>/dev/null || true)"
  fi
  if [[ -z "$ctx" ]]; then
    die "No context available (state missing and no current context)"
  fi

  # check existence
  local state_exists=0 helm_exists=0
  [[ -d "$dir" ]] && state_exists=1
  helm --kube-context "$ctx" status "$ns" -n "$ns" >/dev/null 2>&1 && helm_exists=1

  if [[ "$state_exists" -eq 0 && "$helm_exists" -eq 0 ]]; then
    die "Environment '$name' not found (no state directory, no helm release)"
  fi

  # confirm
  if [[ "$force" -eq 0 ]]; then
    if [[ ! -t 0 ]]; then
      die "Confirmation required. Use -f to force or run interactively"
    fi
    printf 'Destroy %s (namespace, release, ssh entry, state)? [y/N]: ' "$ns"
    read -r ans
    case "$ans" in
    [yY][eE][sS] | [yY]) ;;
    *)
      echo "Cancelled"
      exit 0
      ;;
    esac
  fi

  # kill forward
  if [[ -d "$dir" && -f "$dir/pid" ]]; then
    local fw_pid
    fw_pid="$(cat "$dir/pid")"
    if [[ -n "$fw_pid" ]] && kill -0 "$fw_pid" 2>/dev/null; then
      kill "$fw_pid" 2>/dev/null || true
      wait "$fw_pid" 2>/dev/null || true
    fi
  fi

  # helm uninstall
  helm --kube-context "$ctx" uninstall "$ns" -n "$ns" 2>/dev/null || true

  # delete namespace
  kubectl --context "$ctx" delete namespace "$ns" --ignore-not-found --timeout=120s 2>/dev/null || true

  # ssh block
  if [[ -f "$MANAGED_SSH" ]]; then
    remove_ssh_block "$name"
  fi

  # state dir
  if [[ -d "$dir" ]]; then
    rm -rf "$dir"
  fi

  herdr_machine_rm "$name"

  echo "Environment '$name' destroyed."
}

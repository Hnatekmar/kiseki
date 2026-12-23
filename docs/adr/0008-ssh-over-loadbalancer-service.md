# SSH over a LoadBalancer Service, with port-forward as the fallback

Status: accepted

An environment's SSH used to be reachable only through a per-machine
`ProxyCommand` that ran `kubectl port-forward`; connection facts (context, local
port, kubeconfig path) lived in `~/.local/state/kiseki/<name>/`. Another
machine could not connect without copying that state, and the port-forward
pinned one pod.

The chart now renders an ssh-only Service `<release>-ssh` of type
LoadBalancer, port 22 only — never the ingress http port, so `--address` does
not put an app on the load balancer, and no per-port ingress-nginx TCP service
is needed (SSH has no Host header to route on). Where the cluster gives the
Service an external address — MetalLB on the homelab dev cluster, a cloud
controller elsewhere — `kiseki create` waits briefly for it, writes a direct
`HostName` / `HostKeyAlias` block and records `address` instead of `port` in
the state directory. Where it stays `<pending>` (kind, a cluster with no load
balancer) the existing port-forward path is unchanged. The Service status is
the only switch: there is no MetalLB detection and no extra flag.

The Service is also the registry. `kiseki list` discovers environments from the
cluster (a namespace named `kiseki-<name>` in any context of the kubeconfig)
and reads the Service's address for the ones it did not create; `kiseki ssh
<name>` resolves the same way and connects directly when an address exists, or
bridges over a port-forward otherwise. A machine with the CLI and a kubeconfig
— the notebook with its SSO kubeconfig — needs no local state and no Host
block. No DNS record: the RouterOS `*.dev-k8s.srv…` regexp is matched before
plain records, and a Host block with an address needs no name.

Consequences:

- Addresses come from the cluster's pool (MetalLB `svc-vips`, 172.16.48.1–254
  on dev, where only the ingress VIP is taken). `ssh.lb.sourceRanges` defaults
  to the homelab VLANs (srv, mgmt, iot); kube-proxy's nftables mode implements
  `loadBalancerSourceRanges` before DNAT, so the filter is enforced at the node.
- A VIP is reachable wherever routing and the firewall matrix already allow the
  VLAN; the SSH key (static `ssh.authorizedKey` today) stays the gate.
- Environments created before chart 0.4.7 keep the port-forward path until
  recreated or helm-upgraded; their rows still come from state.
- Access requires an authorized key. Discovery distributes addresses, not
  access; the SSH CA remains a separate decision.
- Rejected: flipping the existing Service to LoadBalancer (it carries the
  ingress http port as the ingress backend); a global ConfigMap registry (a
  denormalised copy of Service status, needing a reconciler to stay honest);
  DNS names per environment (shadowed by the wildcard regexp).
- Tools that ride plain `ssh kiseki-<name>` (herdr-core's `hc machine add`,
  VS Code Remote-SSH, `scp`) need config, not a CLI subcommand: `kiseki
  ssh-config --write` regenerates `~/.ssh/config.d/kiseki` from the same
  discovery (`HostName`/`HostKeyAlias` for an address, a stateless
  `ProxyCommand … proxy` otherwise) and ensures the `Include` line; `kiseki ssh`
  itself still needs no ssh config.

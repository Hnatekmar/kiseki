# Configuration Reference

`kiseki` passes flags to the Helm chart in `charts/kiseki`. Everything a flag sets
can also be set with `--set` or a values file, which is where the options that
have no flag live.

## Chart Values

| Key | Default | Notes |
|-----|---------|-------|
| `image.repository` / `image.tag` | `forgejo.srv.hnatekmar.dev/hnatekmar/kiseki/base` / `fedora45-6` | Prerequisites preinstalled (sshd, zsh, git, curl, tar, findutils, python3, gcc, make, socat, docker-cli, procps-ng, hostname, iproute, which, lsof, diffutils, patch) and anonymously pullable; `--set image.repository=fedora --set image.tag=45` works too, at the cost of mirror fetches on start. Build with `just base-image` |
| `resources.requests.{cpu,memory}` | `1` / `1Gi` | |
| `resources.limits.{cpu,memory}` | `4` / `8Gi` | |
| `gpu.enabled` | `false` | |
| `gpu.count` | `1` | |
| `gpu.runtimeClassName` | `nvidia` | Must name an existing RuntimeClass |
| `ssh.authorizedKey` | `""` | Use `--set-file` |
| `ssh.lb.enabled` | `true` | ssh-only LoadBalancer Service `<release>-ssh`; its external address (MetalLB VIP / cloud LB hostname) is what `kiseki create` writes as a direct Host block — still `<pending>` (kind) falls back to the port-forward path |
| `ssh.lb.sourceRanges` | homelab VLANs (srv, mgmt, iot) | `loadBalancerSourceRanges`; `null` removes the filter |
| `ssh.lb.annotations` | `{}` | Extra annotations on the ssh Service (e.g. a MetalLB address-pool) |
| `extraEnv` | one optional `EXA_API_KEY` ref | Extra `EnvVar` entries for the kiseki container: `value` or `valueFrom` (e.g. `secretKeyRef` to a secret synced by ESO). `*_API_KEY` entries are also written to `/etc/profile.d/50-kiseki-search.sh` and `~/.zshenv`, because sshd does not forward the container environment into SSH sessions |
| `dots.enabled` | `true` | Clones `dots.repo` and runs its installer at start; `false` leaves a plain Fedora shell |
| `dots.repo` | `https://github.com/Hnatekmar/dots.git` | |
| `dots.timeout` | `1200` | Wall-clock cap on the bootstrap in seconds; on timeout sshd starts anyway and the bootstrap can be re-run inside the environment. `0` disables the cap |
| `dots.cache.enabled` | `true` | Mount an NFS export and export it as `DOTS_CACHE_DIR`. Requires `dots.enabled`; a missing export leaves the pod in `ContainerCreating` |
| `dots.cache.server` | `truenas.storage.hnatekmar.dev` | NFS server |
| `dots.cache.path` | `/mnt/data/k8s/workspace/cache` | Export path |
| `dots.cache.mountPath` | `/cache/dots` | Mount point inside the container |
| `tolerations` | control-plane taint | A dev environment may run on a single-node cluster; `--set tolerations=null` drops it |
| `fullnameOverride` | `""` | Optional resource-name override; defaults to the release name |
| `storage.enabled` | `false` | |
| `storage.size` | `10Gi` | |
| `storage.storageClass` | `truenas-nvmeof-kiseki` | The homelab scratch class: TrueNAS `data/encrypted/kiseki` — encrypted at rest, hourly local snapshots, no backup (ADR 0007) |
| `ingress.enabled` | `false` | |
| `ingress.host` / `ingress.port` | `""` / `3000` | |
| `ingress.className` | `nginx` | |
| `ingress.clusterIssuer` | `letsencrypt-cloudflare` | |
| `ingress.tls` | `true` | |
| `ingress.annotations` | `{}` | |
| `ports` | `[]` | Extra container ports, documentation only |
| `extraContainers` | `[]` | Sidecars |
| `extraVolumes` | `[]` | Pod-level volumes |
| `extraVolumeMounts` | `[]` | Mounts added to the dev container |
| `extraInitContainers` | `[]` | Run to completion before anything else |
| `docker.enabled` | `false` | Needs a namespace at the privileged Pod Security level |
| `docker.image.repository` / `.tag` | `docker` / `28-dind` | |
| `docker.storage.sizeLimit` | `20Gi` | |

## Sidecar Keys

| Key | Effect |
|-----|--------|
| `extraContainers` | Sidecars as full container specs; declared ports are waited on |
| `extraVolumes` | Pod-level volumes the sidecars can mount |
| `extraVolumeMounts` | Mounts added to the dev container |
| `extraInitContainers` | Run to completion before anything else starts |

A volume is only visible to the dev container when it also appears in
`extraVolumeMounts`; sidecars mount it through their own `volumeMounts`.

Sidecar state is ephemeral unless its volume points at a claim. `--persistence`
creates one PVC named after the release, mounted as the volume `data` at
`/root`; a sidecar that needs durable state can mount that claim under its own
path, or use a PVC created alongside the release.

## Storage

`storage.enabled` mounts the claim at `/root`, not `/data`. Everything under
`/root` survives a restart: dotfiles, toolchains, caches, shell history, and the
dots bootstrap. `/workdir` stays ephemeral because provisioning pulls the dots
checkout again on every start.

The claim is scratch, not a record: the source of truth is outside the
environment — code pushed to the forge, deliverables on the shared NAS tree,
decisions in memory — and `kiseki destroy` deletes the volume. The homelab dev
cluster's default class, `truenas-nvmeof-kiseki`, sits on the TrueNAS dataset
`data/encrypted/kiseki`, a child of the encrypted root: the zvols are encrypted
at rest (same passphrase key, unlocked with the rest of `data/encrypted` after a
NAS power cycle), an hourly recursive snapshot task keeps 48 hours of them on
the NAS so a mistake inside the environment can be undone, and nothing is
replicated to the backup pool. Restoring is manual ZFS work on the NAS; there is
no `kiseki restore`.

The Deployment uses the `Recreate` strategy so a restart detaches the
`ReadWriteOnce` volume before the new pod starts. To restart an environment:

```bash
kubectl rollout restart deployment/kiseki-<name> -n kiseki-<name>
```

## SSH access

SSH is published on a Service of its own, `<release>-ssh`: type LoadBalancer,
port 22 only — never the ingress http port, so an app published with
`--address` does not land on the load balancer. What the cluster does with that
Service decides how the CLI connects:

- **an external address** (`status.loadBalancer.ingress[0]`: a MetalLB VIP on
  the homelab dev cluster, a hostname from a cloud controller) → `kiseki create`
  waits for it (`KISEKI_SSH_LB_WAIT` seconds, default 15) and writes a direct
  `HostName` / `HostKeyAlias` block; the state directory holds `address`
  instead of `port`;
- **no address** — the Service stays `<pending>` on a cluster with no load
  balancer (kind) or with a chart before 0.4.7 — → the port-forward fallback is
  unchanged (`ProxyCommand … proxy %h`, local port in the state directory).

`kiseki list` and `kiseki ssh <name>` work from any machine that has the CLI
and a kubeconfig, local state or not: `list` also reports environments it
discovers in the cluster (a namespace named `kiseki-<name>` in any context) and
reads the Service's address for the ones it did not create, and `kiseki ssh
<name>` picks the transport the same way — direct to the address when there is
one, a port-forward bridge otherwise. `ssh kiseki-<name>` keeps working wherever
`create` wrote the Host block.

The environment's SSH key is its own, not the caller's: `kiseki create` generates
an ed25519 pair, trusts the public half in the pod (plus any extra `--ssh-key`
public keys) and stores the private half in the env namespace as Secret
`kiseki-<name>-client-key`. `kiseki ssh <name>` and `kiseki ssh-config
[--write]` fetch it with the kubeconfig and cache it at
`~/.local/state/kiseki/<name>/id_ed25519` (0600); the generated Host block
carries `IdentityFile` and `IdentitiesOnly yes`. Any machine with cluster access
connects, so there are no key files to pass around — and anyone who can read
secrets in the namespace can read the key (they could also exec into the pod).

For tools that shell out to `ssh kiseki-<name>` — herdr-core (`hc machine add`),
VS Code Remote-SSH, `scp`, `sftp` — `kiseki ssh-config [--write]` prints (or
installs as the managed file `~/.ssh/config.d/kiseki`, making sure
`~/.ssh/config` includes it) a `Host kiseki-<name>` block per known
environment: `HostName`/`HostKeyAlias` for a LoadBalancer env, a
`ProxyCommand <kiseki> proxy` otherwise (the proxy resolves the context and
tunnel itself on a machine that has no state for the env). The file is
regenerated wholesale, so environments that no longer exist drop out. With
`--write`, when herdr-core's `hc` is on `PATH`, every environment missing from
`hc machine ls` is added too (`hc machine add kiseki-<name> --name <name>
--install`), so the flow is: create the env anywhere, run `kiseki ssh-config
--write` on the machine with herdr, connect. Machines herdr already has are
left alone; `KISEKI_NO_HERDR=1` turns the herdr step off.

Generated blocks and `kiseki ssh` do not forward your SSH agent by default:
herdr-core keeps its machine connection open for as long as it runs, so
`ForwardAgent yes` would give every pane (and every coding agent) in the
environment all keys in your agent the whole time. `KISEKI_FORWARD_AGENT=1`
opts in and emits `ForwardAgent yes` / `-o ForwardAgent=yes`. Without it,
forward one session explicitly when you need it — `ssh -A kiseki-<name>` from
the machine with the agent. The environment turns the per-session forwarded
socket into a stable path, `~/.ssh/agent.sock`: `up.sh` installs an `~/.ssh/rc`
that re-points the link on every SSH session and exports `SSH_AUTH_SOCK` to
that path from `/etc/profile.d/30-kiseki-agent.sh` and `~/.bashrc`, so
herdr-core panes and `zsh -l -c` environment captures find the agent while the
`ssh -A` session is open and lose it when it closes. With no forwarding
session the link dangles and ssh falls back to keys in `~/.ssh`.

When the CLI runs where herdr-core is installed (`hc` on `PATH`), the two
commands keep herdr in step on their own: `kiseki create` adds the machine
(`hc machine add kiseki-<name> --name <name> --install`, the flag copies `hc`
into the environment — without it its terminals report *hc is not installed on
kiseki-<name>*), and `kiseki destroy` forgets it (`hc machine rm <name>`). It is
best effort: a failing `hc` only prints a note and never fails the env
operation, and `KISEKI_NO_HERDR=1` turns it off. From a machine without `hc` —
or for a machine herdr knows under another name — do it by hand:

```sh
hc machine rm <name>
hc machine add kiseki-<name> --name <name> --install
```

## Per-env secrets (External Secrets Operator)

The chart can pull one OpenBao KV path into the environment as environment
variables. The cluster needs ESO and a ClusterSecretStore for the on-prem
`kiseki` mount (`deploy/exa-credentials.yaml` installs `kiseki-dev`; the role it
uses may read `kiseki/data/exa` and `kiseki/data/envs/*`). Write the values,
then create the environment with the switch on:

```sh
bao kv put kiseki/envs/<name> HINDSIGHT_API_URL=http://... HINDSIGHT_API_KEY=...
kiseki create <name> --set secrets.eso.enabled=true     # or -f a values file
```

The chart renders an ExternalSecret `<release>-env` that syncs every key of
`envs/<name>` (override with `secrets.eso.key=`) into the Secret
`<release>-env`; the dev container consumes it with `envFrom`, and the pod
mounts it non-optionally, so it waits Pending until the first sync lands
instead of starting the environment without its secrets. An explicit `extraEnv`
entry of the same name wins over the synced key. Values change only on the next
pod start; the ExternalSecret refreshes the Secret hourly
(`secrets.eso.refreshInterval`). Without the switch no ExternalSecret is
rendered, so kind and clusters without ESO need no CRDs; another cluster points
`secrets.eso.store` at its own ClusterSecretStore.

## Docker

`--docker` adds a privileged `docker:dind` sidecar and points the dev container
at it with `DOCKER_HOST=tcp://127.0.0.1:2375`. The sidecar starts dockerd with
explicit `--host` flags: the image entrypoint would otherwise add
`tcp://0.0.0.0:2375`, exposing an unauthenticated Docker API on the flat pod
network. With the flags it listens on the pod's loopback and its own unix socket
only — sidecars share the pod netns, so the dev container still reaches it and
no other pod can.

That removes the cross-pod exposure, not the trust model: the sidecar must be
privileged (no unprivileged variant builds images inside a pod), so anything in
the environment can reach a daemon that can reach the node. Treat a `--docker`
environment as trusted code; run untrusted code in an environment without
`--docker`. The namespace has to be labeled for privileged Pod Security
admission.

## Ingress

`ingress.enabled` requires `ingress.host`. The chart renders one Service port and
one Ingress rule, with a cert-manager certificate when `ingress.tls` is true, so
the cluster needs:

- an ingress controller (the default assumes `ingressClassName: nginx`),
- the ClusterIssuer named by `ingress.clusterIssuer`,
- a DNS record for `ingress.host` pointing at the controller.

The app inside the container must bind `0.0.0.0`. `ingress.port` is the container
port, and the CLI rejects `22`.

## Chart Install Without the CLI

```bash
helm install kiseki-work charts/kiseki \
  --namespace kiseki-work --create-namespace \
  --set-file ssh.authorizedKey="$HOME/.ssh/id_ed25519.pub"
```

Resource names equal the release name. A hand-installed chart that enables
`docker` must label its namespace first:

```bash
kubectl label namespace kiseki-work pod-security.kubernetes.io/enforce=privileged
```

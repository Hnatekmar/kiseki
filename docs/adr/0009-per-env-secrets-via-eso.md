# Per-env secrets via the External Secrets Operator

Status: accepted

An environment needs a small set of secrets that differ per env (a memory
endpoint and its API key, tokens, …). Until now the chart only had a static
`extraEnv` (used for the exa web-search key, synced by the cluster-wide
`ClusterExternalSecret` into namespaces labelled `hnatekmar.dev/search-key`),
so anything per-env landed in the values file or in the OpenBao policy by hand.

The chart now renders an ExternalSecret `<release>-env` when
`secrets.eso.enabled=true`: it extracts every key of one OpenBao KV path
(`kiseki/envs/<name>` by default, where `<name>` is the release name without the
`kiseki-` prefix; `secrets.eso.key` overrides) through the ClusterSecretStore
`secrets.eso.store` (`kiseki-dev` on the dev cluster — the on-prem OpenBao
mount `kiseki`, whose role may read `kiseki/data/exa` and `kiseki/data/envs/*`).
The synced Secret `<release>-env` is consumed by the dev container with
`envFrom`, and the pod also mounts it non-optionally — kubelet will not start
the container until ESO has created the Secret, so a missing path (or a broken
store) leaves the environment `Pending` instead of running without its secrets.
An explicit `extraEnv` entry wins over a synced key of the same name.

Consequences:

- The default is off: kind and clusters without ESO render no ExternalSecret
  and need no CRDs; another cluster uses its own store name.
- One path per env keeps the vault-policy boundary simple: the role reads a
  prefix (`envs/*`), not per-env grants; `kiseki destroy` deletes the namespace
  and leaves the OpenBao entry for the next env of the same name.
- Values are env vars, read once per container start (envFrom); the
  ExternalSecret refreshes the Secret hourly but a running environment only
  picks changes up on the next pod start.
- Nothing in the chart talks to OpenBao directly; ESO is the only consumer,
  same as the exa secret.

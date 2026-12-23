# Scratch storage is encrypted at rest with hourly snapshots, not backed up

Status: accepted

`--persistence` claims a volume for `/root`, and that volume holds working state,
not records. It still must not sit in plaintext on the NAS: an environment ends
up with tokens, shell history and cloned private repositories in its home. The
default StorageClass `truenas-nvmeof-kiseki` therefore provisions zvols under
`data/encrypted/kiseki`, a child of the TrueNAS encrypted root `data/encrypted`:
the zvols inherit that root's passphrase key, so the environment's `/root` is
encrypted at rest and nothing new has to be unlocked after a NAS power cycle.
The older `data/nvmeof` dataset is plaintext and stays the parent for the
cluster's other block volumes; it is not the right place for scratch.

An hourly recursive snapshot task over `data/encrypted/kiseki` (48 h retention,
local only) covers the one failure an environment actually has: a mistaken
delete or overwrite inside it. It is deliberately **not** replicated to the
backup pool. The claim is scratch — the forge holds code (push before destroy),
the shared NAS tree holds deliverables, memory holds decisions — and replicating
a churning 10–20Gi volume spends the backup pool on deleted docker layers. The
earlier placement on `data/nvmeof` inherited the daily recursive snapshot and
the replication job by accident; its replica sat ~100Gi above the live volumes.

Consequences:

- `data/encrypted/kiseki` shares the encrypted root's key. After a NAS power
  cycle an environment that starts before the passphrase is entered fails to
  mount its claim, the same way the hermes export does; unlocking
  `data/encrypted` restores all of them.
- Restoring is manual ZFS work on the NAS (clone the snapshot, copy the files
  back) — there is no `kiseki restore`.
- A snapshot on a zvol does not block `kiseki destroy`: verified by snapshotting
  a test claim, then deleting its pod and PVC (PVC, PV and zvol all gone).
- `truenas-nvmeof` stays the durable block class; do not point durable
  workloads at the kiseki class and do not add it to a replication job.
- Rejected: LUKS inside the pod over the PVC (unlock at pod start, resize and
  crash recovery become kiseki's problem, for no gain over an encrypted
  parent); leaving scratch plaintext and "just keeping secrets out" (they do
  land there); tying the volumes to `data/encrypted/hermes` (scratch inside the
  hermes dataset's snapshot, replication and export boundary).

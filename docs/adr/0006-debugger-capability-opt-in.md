# Debugger capability is opt-in

Status: accepted

Delve, gdb and strace may not attach to a process without `CAP_SYS_PTRACE`. The
capability is absent from the container's bounding set by default, and the
container's default seccomp profile only permits the `ptrace` and
`process_vm_readv`/`process_vm_writev` syscalls when that same capability is
present, so there is no syscall-level workaround. Every kiseki environment is
built for code, and a debugger that fails with `operation not permitted` is a
broken promise, so the capability has to be available. How it became available
is the decision.

`kiseki create --ptrace` sets `ptrace.enabled` in the chart, which adds
`SYS_PTRACE` to the dev container's `capabilities.add`. The capability is
outside the set the baseline Pod Security standard admits, so the flag also
labels the namespace it creates `pod-security.kubernetes.io/enforce=privileged`
— the same widening `--docker` already needs, scoped to one disposable
namespace and printed by the CLI.

We rejected enabling the capability unconditionally. Baseline is the level every
environment can hold, and most of them never debug; making all of them
privileged to serve the minority would silently turn off the admission control
that keeps a compromised environment from scheduling privileged pods. We also
rejected `privileged: true` on the dev container (it grants far more than
ptrace, including device access and every capability at once) and a seccomp
profile of `Unconfined` (it removes syscall filtering without granting the
capability, so ptrace still fails). Documenting a manual `kubectl patch` of the
Deployment was rejected for the reason in ADR-0002: a hand edit is lost on the
next `helm upgrade`, and the failure it works around reads as a pod that never
starts. The cost of the chosen path is one more flag, and that a `--ptrace`
environment advertises a privileged namespace; the CLI prints the label so the
widening is never silent.

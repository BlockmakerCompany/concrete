# Contributing to Concrete

Thank you for your interest in contributing to **Concrete** — a high-performance
memory synchronization agent written entirely in **x86_64 Linux Assembly** (NASM
+ LD, no libc), with a zero-copy UDP data plane and a POSIX Shared Memory
consumer interface.

This document defines the non-negotiable bar for any contribution: **everything
proposed must be well documented and fully tested before it is reviewed.** The
goal is to keep the engine's `O(1)` hot path, its zero-syscall packet processing,
and its "everything by hand, no dependencies" philosophy intact.

---

## Table of contents

- [Ways to contribute](#ways-to-contribute)
- [Before you start](#before-you-start)
- [Development environment](#development-environment)
- [Pull request process](#pull-request-process)
- [Pull Request Checklist (hard gate)](#pull-request-checklist-hard-gate)
- [Documentation guidelines](#documentation-guidelines)
- [Testing guidelines](#testing-guidelines)
- [Assembly code style](#assembly-code-style)
- [Commit conventions](#commit-conventions)
- [Code of conduct](#code-of-conduct)

---

## Ways to contribute

- **Report bugs** — protocol violations, memory-safety issues, ordering bugs,
  crashes, mesh convergence problems.
- **Propose features** — new wire-protocol capabilities, mesh improvements,
  packaging, tooling.
- **Fix issues** — start from an open issue or open one first.
- **Improve docs and tests** — clearer docs and stronger suites are always
  welcome.

---

## Before you start

1. **Open an issue first** for anything beyond a trivial fix. Describe the problem
   and the intended approach so it can be agreed before code is written.
2. Read the architecture guide:
   [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md). It documents the packet flow,
   the CAS/HLC ordering invariants, the DNS discovery state machine, and the SHM
   memory map. Breaking those invariants corrupts the hot path.
3. Read [`docs/KUBERNETES.md`](docs/KUBERNETES.md) if your change touches the
   Helm chart or deployment topologies.
4. If your change touches the wire protocol or ordering, study the
   `src/sync/` modules first: `seq_guard` (CAS LWW), `seq_clock` (HLC
   auto-stamp + anti-replay horizon), and `mesh_relay` (TTL fan-out).

---

## Development environment

Required:

- `nasm` (assembly)
- `binutils` (`ld`)
- `make`, `bash`

Optional (only for specific targets):

- `python3` — protocol & ordering integration tests (`tests/unit/`, `tests/sys/`)
- `docker` & `docker compose` — security fuzz audit, chaos suite, example stacks
- `go` — high-frequency stress benchmark (`scripts/bench.go`)
- `helm` — chart linting & template validation (`tests/k8s/`)

Build and run:

```bash
make clean && make        # builds bin/concrete_core and bin/concrete_trigger
sh scripts/setup_shm.sh   # initializes the SHM segment (permissions & size)
./bin/concrete_core       # starts the synchronization agent (UDP 8080)
```

---

## Pull request process

1. Fork the repository and create a branch from `main`.
2. Implement the change with **inline comments** explaining the non-obvious parts.
3. Add or update **tests** as required below.
4. Add or update **documentation in `docs/`** as required below.
5. Run the full verification suite and include the results in the PR description.
6. Open the PR with a description covering: **what changed, why, and how it was
   tested**.

---

## Pull Request Checklist (hard gate)

A PR is only reviewable when **every** item below is satisfied. Reviewers should
reject PRs that skip documentation or tests, even if the code looks correct.

### 1. Documentation — mandatory

- **Every behavior, protocol, memory-layout, or architecture change MUST be
  documented** in two places:
  - **Inline comments** in the `.asm`/`.inc`/script explaining *why* at the
    instruction/block level (not just *what*).
  - **A markdown document under `docs/`** explaining the design, rationale, and
    trade-offs at a level a newcomer can follow.
- A `docs/` document is **required** when the change:
  - alters the Wire Protocol v2 frame (the 80-byte layout, magic, TTL, block
    bounds, sequence semantics) or any acceptance criteria;
  - changes a data structure, the SHM memory map, or any on-wire/on-disk format;
  - changes ordering guarantees (CAS guard, HLC auto-stamp, anti-replay horizon);
  - introduces a new subsystem, build target, mesh mode, or operational workflow;
  - affects the performance invariants documented in `README.md`.
- The `docs/` documents must stay **consistent with the code**. If you change a
  documented behavior, update the document in the same PR.
- **Language: English only.** Comments, docs, commit messages, and test output
  must be in English.

### 2. Tests — mandatory

- **Every change must ship with tests.** A change that cannot be tested is not
  mergeable until that gap is closed or explicitly justified in the PR.
- New pure module (no syscalls) → mandatory `*_test.c` sidecar in the same
  directory (see `src/net/*_test.c`, `src/sync/seq_guard_test.c`), executed by
  [`tests/run_unit_tests.sh`](tests/run_unit_tests.sh).
- Ordering / protocol change (`seq_guard`, `seq_clock`, frame bounds) → extend
  the Python + `strace` harness under `tests/unit/`:
  `test_seq_ordering.py`, `test_frame_v2_bounds.py`, `test_auto_stamp.py`,
  `test_poison_horizon.py`, `test_mesh_relay_ttl.py`.
- Hot-path or syscall-related change → extend the syscall audits under
  `tests/sys/` (e.g. `test_hotpath_syscalls.sh`, `test_explicit_seq_bypass.sh`,
  `test_relay_nonblocking.sh`).
- Mesh / DNS discovery change → extend `tests/sys/test_dns_*.py` and, when the
  change affects convergence, the chaos suite (`tests/chaos/`).
- Change to the examples or Helm chart → update
  `tests/e2e/test_examples_smoke.sh` and/or `tests/k8s/test_helm_mesh.sh`.
- Where practical, demonstrate the test **fails before** the fix and **passes
  after** (red-green).
- No new dependency may be introduced to the engine itself; test-only tooling is
  acceptable if it is optional and documented.

### 3. Verification — mandatory, with evidence

Run these before requesting review and paste the results in the PR:

```bash
make clean && make             # builds clean
sh scripts/setup_shm.sh        # SHM environment ready
./tests/run_unit_tests.sh      # mandatory: pure-module C suites
```

Additionally, depending on the change:

```bash
python3 tests/unit/test_seq_ordering.py     # ordering / LWW changes
python3 tests/unit/test_frame_v2_bounds.py  # protocol / frame changes
python3 tests/unit/test_auto_stamp.py       # HLC auto-stamp changes
python3 tests/unit/test_poison_horizon.py   # anti-replay changes
./tests/sys/test_hotpath_syscalls.sh        # hot-path / syscall changes
./tests/chaos/test_partition_heal.sh        # mesh replication changes
./tests/e2e/test_examples_smoke.sh          # example stacks
./tests/k8s/test_helm_mesh.sh               # Helm chart changes
sh scripts/security_fuzz.sh                 # parser / socket hardening (Docker)
go vet scripts/bench.go                     # bench.go changes
bash -n tests/*.sh scripts/*.sh             # shell changes
```

Integration tests that exercise the engine each launch their own
`bin/concrete_core` as a short-lived child and clean up via SIGTERM — no manual
setup beyond `scripts/setup_shm.sh`.

### 4. Performance invariants — no regressions

- Preserve the `O(1)` event-processing hot path (`epoll_wait` loop) and the
  **zero-allocation / no-libc** property.
- The steady-state packet path must remain **zero-syscall after `recvfrom`**:
  validation, CAS ordering, auto-stamp, and the SHM write all happen in
  registers and `.bss` (audited by `tests/sys/test_hotpath_syscalls.sh`).
- Respect the CAS/HLC invariants documented in
  [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md): last-write-wins ordering,
  strictly monotonic auto-stamps, and the anti-replay horizon that cannot be
  frozen by poisoned packets.
- Keep the production build minimal (~10KB static binary, < 1MB RSS). If a
  change trades correctness for speed — or speed for correctness — state it
  explicitly in the PR.

---

## Documentation guidelines

- `docs/` holds process and architecture documents. Existing files:
  - [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md) — packet flow, CAS/HLC
    invariants, DNS state machine, SHM memory map.
  - [`docs/KUBERNETES.md`](docs/KUBERNETES.md) — topology decision guide and
    hardening.
- Inline comments explain *why* a block exists; `docs/` explains *how the system
  fits together*. Do not duplicate: reference the document instead of pasting it.
- Keep tables, command examples, protocol layouts, and metrics in docs
  **verifiable and current**.

---

## Testing guidelines

There is no single master runner; suites are grouped by layer:

- **Pure-module C suites** ([`tests/run_unit_tests.sh`](tests/run_unit_tests.sh)) —
  each `src/**/<module>_test.c` is compiled together with its `<module>.asm`
  into a temp directory, executed in the foreground, and cleaned up on exit.
  Filter by directory: `./tests/run_unit_tests.sh src/sync`.
- **Protocol & ordering integration tests** (`tests/unit/`) — Python + `strace`
  harness covering the roadmap acceptance criteria. Each test launches its own
  `bin/concrete_core` as a short-lived child.
- **Syscall audits** (`tests/sys/`) — hot-path zero-syscall guarantees,
  explicit-seq bypass, non-blocking relay, DNS discovery/churn.
- **Chaos suite** (`tests/chaos/`, Docker) — concurrent flood convergence,
  netem reorder, split-brain heal, storm bounds.
- **E2E & Kubernetes** (`tests/e2e/`, `tests/k8s/`) — example stack smoke test
  and Helm lint/template/cluster validation.
- **Security fuzz** (`scripts/security_fuzz.sh`, Docker) — malformed, truncated,
  and out-of-bounds UDP packets against an isolated container.
- **Benchmark** (`scripts/bench.go`) — high-concurrency Go stresser for
  throughput and latency measurements.

- Each new suite must be a standalone executable script (or Python harness)
  that exits non-zero on failure and launches/cleans up its own resources.
- Update this file and the test inventory in `README.md` when adding a suite.

---

## Assembly code style

- NASM, 64-bit (`elf64`), Intel syntax, no libc: kernel services via direct
  syscalls; shared constants and macros live in the `.inc` files
  (`src/concrete.inc`, `src/config.inc`, `src/net/dns_defs.inc`).
- One module per concern, mirroring the existing layout:
  `src/` (baseline engine), `src/sync/` (ordering & mesh relay),
  `src/net/` (RFC 1035 DNS discovery).
- Comment every basic block with *why* it exists; use `;` comments, not prose
  that restates the instruction.
- Keep bounds-checking strict: magic, TTL, block ID, sequence horizon, and
  buffer sizes are validated in registers before any memory is touched.
- Keep the hot path free of branches, syscalls, and memory traffic that the
  register set can absorb; new state belongs in `.bss` tables when possible.
- No runtime dependencies.

---

## Commit conventions

Use [Conventional Commits](https://www.conventionalcommits.org/):

- `feat:` — new feature or subsystem.
- `fix:` — bug, memory-safety, or protocol fix.
- `refactor:` — behavior-preserving change.
- `docs:` — documentation only.
- `test:` — tests only.
- `chore:` — build, tooling, or housekeeping.

Keep messages in English, imperative mood, and reference the issue when relevant.

---

## Code of conduct

Be respectful, assume good intent, and keep reviews focused on the code. No
harassment or discrimination. Maintainers reserve the right to reject
contributions that do not meet the bar above, and to ask for changes before a PR
is merged.

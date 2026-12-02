# AGENTS.md — Working rules for agents in La Roca Micro-Identity

## 🚫 Critical rule: no host processes and no custom mocks

1. **Never launch long-lived processes on the host machine** (`nc -lk`, the
   `laroca-identity` engine in the background with `&`, daemons, listeners,
   `strace` over host processes):
   - Agent shells die on any session restart; background children are left
     **orphaned** and *unsignalable* (`kill` → `Permission denied`), permanently
     blocking host ports.
   - `wait` on an orphaned process hangs tests indefinitely.
2. **Custom mocks are forbidden:** never write fake servers in Python, Bash, `nc`
   or `socat` to simulate dependencies. All integration tests must run against
   **real services** (Micro-KV, PubSub) or **WireMock** (for HTTP APIs such as the
   Rules Engine), orchestrated with **`docker compose`**.

### Operational execution and testing rules

- **Integration stack → `docker compose`:** bring up the `laroca-identity` engine
  together with the real-service containers and WireMock via `docker compose` using
  a deterministic project name (`-p laroca-test`).
- **Internal networks instead of fixed host ports:** services inside `docker compose`
  must talk to each other by service name on the internal Docker network. If a port
  must be exposed to the host, use dynamic assignment (`-P` or port `0`), never
  hardcoded fixed host ports.
- **Deterministic cleanup with `docker compose`:** always run `down -v --remove-orphans`
  both **before** bringing up the suite (preventive sweep after previous shell crashes)
  and in a `finally`/`trap` block at the end:
  ```bash
  docker compose -f tests/docker-compose.test.yml -p laroca-test down -v --remove-orphans 2>/dev/null || true
  ```
- **Short host processes are acceptable:** only unit tests compiled in `/tmp/`
  (`*_test.c`) or test drivers (`bin/*_driver`) run in the *foreground* and exit on
  their own. Any `command &` that outlives the script is forbidden.
- **Static binary:** `laroca-identity` is 100% static; it is mounted directly by
  volume into a minimal image (`alpine` or `debian-slim`) inside the `docker-compose`.

Details and proven recipes: [`docs/TESTING.md`](docs/TESTING.md).

## 🏗️ Code Architecture & Methodology (Mandatory)

- **Active skill:** all Assembly development must strictly follow
  `.agents/skills/assembly-architect/SKILL.md` (150-line ceiling per `.asm`,
  ABI sidecar `.md` capped at 35 lines with no C code, and per-directory
  `INDEX.md` files).
- **Project target & ABI:** `x86_64` | `NASM` syntax | `System V AMD64 ABI` calling
  convention | static Linux ELF binary (no dynamic `libc`).
- **Testing boundary (host vs. docker compose):**
  - *Pure unit tests (`*_test.c`)*: mandatory for `Pure` modules (parsers, crypto,
    in-memory structures). Always run via `./tests/run_unit_tests.sh [optional_path]`
    (compiles in `/tmp/`, runs in the foreground, and auto-cleans artifacts).
  - *Integration / network tests* (sockets, KV, PubSub, WireMock, `laroca-identity`
    engine): **100% via `docker compose`** against real services and WireMock.

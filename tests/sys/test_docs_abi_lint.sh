#!/usr/bin/env bash
# T4.3.1 - Documentation & ABI Contract Linter (Story 4.3)
#
# Enforces the assembly-architect documentation contract:
#   1. Every src/**/*.asm has a paired .md ABI sidecar.
#   2. Every sidecar is <= 35 lines.
#   3. docs/ARCHITECTURE.md and docs/KUBERNETES.md exist and are non-empty.
#   4. Fenced shell/yaml snippets in README.md are syntactically balanced.
set -u

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
fail() { echo "[docs-lint] FAIL: $*" >&2; exit 1; }
ok=0

# 1 + 2: ABI sidecar presence and 35-line ceiling
for asm in $(find "$ROOT/src" -name '*.asm' | sort); do
    md="${asm%.asm}.md"
    [ -f "$md" ] || fail "missing ABI contract for $asm"
    lines=$(wc -l < "$md")
    [ "$lines" -le 35 ] || fail "$md exceeds 35 lines ($lines)"
    ok=$((ok + 1))
done
echo "[docs-lint] ABI contracts OK ($ok files, all <= 35 lines)"

# 3: documentation suite presence
for doc in docs/ARCHITECTURE.md docs/KUBERNETES.md; do
    [ -s "$ROOT/$doc" ] || fail "$doc missing or empty"
done
echo "[docs-lint] documentation suite OK (ARCHITECTURE, KUBERNETES)"

# 4: fenced code blocks in README are closed
blocks=$(awk '/^```/{n++} END{print n+0}' "$ROOT/README.md")
[ $((blocks % 2)) -eq 0 ] || fail "README.md has unclosed fenced code blocks"
echo "[docs-lint] README fences OK ($blocks fences, balanced)"

echo "[docs-lint] ALL GREEN"
exit 0

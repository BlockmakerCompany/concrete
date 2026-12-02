# Subsystem: `/src/net`

## 1. Boundaries & Shared Definitions (`.inc`)
- **Owns:** Boot-time DNS service discovery: `/etc/resolv.conf` parsing, RFC 1035
  query assembly, UDP exchange with the nameserver, response/A-record parsing,
  and the IPv4 cache consumed by the Epic 3 IPC clients. Story 2.2 adds the
  multi-A Headless mesh extractor (`dns_mesh_parse.asm`).
- **Anti-Scope:** Never called from the epoll loop or an HTTP handler (boot
  phase only). No web/IPC transport, no JSON, no heap allocation.
- **Shared `.inc`:** `../config.inc` (`SYS_*`, `SOCK_DGRAM`, `SO_RCVTIMEO`,
  `SA_*`, `TIMEVAL_SIZE`), `dns_defs.inc` (RFC 1035 frame constants).

## 2. Public Entry Points vs. Internal Flow
- **External API:** `dns_boot_resolve` (boot gate), `dns_resolve_cfg` (single
  host), plus the `.bss` caches `dns_kv_ip`, `dns_ps_ip`, `dns_rules_ip`.
- **Internal Call Chain:** `dns_boot_resolve` → `dns_resolve_cfg` →
  (`parse_ipv4` | `dns_resolve_host` → `dns_nameserver_load` →
  `resolv_conf_nameserver`, `dns_build_query` → `dns_udp_exchange` →
  `dns_parse_response` → `dns_skip_name`).

## 3. Module Registry
| Module (`.asm`) | Type | Test | Signature (`Inputs -> Outputs`) | Exact Behavior & Edge Cases |
|-----------------|------|------|---------------------------------|-----------------------------|
| `resolv_conf.asm` | Pure | `resolv_conf_test.c` | `(RDI=buf, RSI=len) -> EAX=IPv4\|0` | First usable `nameserver`; skips IPv6/comments/bad quads. |
| `dns_qname.asm` | Pure | `dns_qname_test.c` | `(RDI=dst, ESI=cap, RDX=host, RCX=len, R8D=txid) -> EAX=len\|-1` | RFC 1035 header + QNAME; `.` splits labels, `-` is data. |
| `dns_name_skip.asm` | Pure | `dns_name_skip_test.c` | `(RDI=start, RSI=end) -> RAX=after\|0` | Bound-checked labels/pointers; composed inside `dns_parse.asm`. |
| `dns_parse.asm` | Pure | `dns_parse_test.c` | `(RDI=buf, RSI=len, EDX=txid) -> EAX=IPv4\|0` | Validates id/QR/rcode; skips CNAMEs; first A/IN wins. |
| `dns_mesh_parse.asm` | Pure | `dns_mesh_parse_test.c` | `(RDI=buf, RSI=len, EDX=txid, RCX=peer_buf, R8D=port_be) -> EAX=0..64\|-1` | Headless mesh extractor: all `A/IN` records -> `sockaddr_in` slots (AF_INET, port, addr); skips CNAME/AAAA/`0.0.0.0`; caps at 64; `-1` on malformed (caller keeps old table). Owns `dns_qbuf` + `peer_staging_buf` staging. |
| `dns_nameserver.asm` | Syscall-IO | N/A (Integration) | `() -> EAX=IPv4\|0` | `open`/`read`/`close` resolv.conf once; cached in `.bss`. |
| `dns_udp.asm` | Syscall-IO | N/A (Integration) | `(RDI=q, ESI=qlen, EDX=ns, RCX=rbuf, R8D=cap) -> EAX=len\|0` | Transient UDP socket; 2 s `SO_RCVTIMEO`; always closes. |
| `dns_resolve.asm` | Syscall-IO | N/A (Integration) | `(RDI=host, RSI=len) -> EAX=IPv4\|0` | Literal fast path; else build/send/parse; txid = time^len. |
| `dns_boot.asm` | Orchestration | N/A (Integration) | `() -> dns_*_ip caches / noreturn` | Hard-fails stderr + `exit(1)` before any TCP socket. |

## 4. Quick Routing ("Which file do I open?")
- **Need to resolve all configured hosts at boot?** → `dns_boot.md`
- **Need to resolve one host / understand literal detection?** → `dns_resolve.md`
- **Debugging an outbound DNS packet?** → `dns_qname.md` / `dns_udp.md`
- **Debugging a reply that yields no IP?** → `dns_parse.md` / `dns_name_skip.md`
- **Nameserver not found?** → `resolv_conf.md` / `dns_nameserver.md`

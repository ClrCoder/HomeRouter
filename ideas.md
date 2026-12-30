# HomeRouter ideas

Working notes from design discussions. Nothing here is implemented yet.

## Principles

- **HomeRouter is glue.** The Linux kernel, nftables, systemd,
  systemd-networkd, Podman and dhcpd do the real work. HomeRouter decides what
  each tool should be told, renders its configuration, and runs the few system
  actions it needs. Drive existing tools rather than reimplementing them.
- **PowerShell is the config language.** It replaces `router-config.yaml`,
  giving comments, variables, reuse and real validation without a YAML
  parser. Config is trusted code from the user's fork. Loading config only
  describes desired state; it must never change the system.
- **The fork is the distribution.** Users fork the repository and customize
  the root config, or modules when needed. The same checkout deploys to the
  current machine or to test VMs.

## Top-level architecture

```mermaid
flowchart LR
    A[PowerShell config] -->|render| B[Desired-state files]
    B -->|commit| C[Git store]
    C -->|apply| D[Real system]
```

1. **Config → render.** Running the PowerShell config is a transpiler: it
   only produces native files (Compose projects, systemd units, networkd
   files, nftables rules, pppd peers, scripts). It never touches the system.
2. **Render → git.** Rendered output is committed to a git store, so every
   desired state is a versioned, diffable commit.
3. **Git → system.** An apply step takes a commit and makes the system match
   it. From then on native tools (systemd, Podman, networkd, nftables) own
   startup, restarts and runtime behavior; HomeRouter does not run at runtime.

## Rendering and applying

- **Simplest apply model:** compare rendered files with the applied ones; if
  a namespace's files changed, replace them and restart that namespace. A
  container's network namespace starts empty, so setup never has to diff live
  state, and anything removed from the config is simply not recreated.
- **Removing stale files:** rendered files live under HomeRouter's own tree;
  system locations (for example `/etc/systemd/system`) hold symlinks into it.
  Symlinks pointing into our tree mark what we own, so stale links can be
  removed safely. Units being removed are stopped and disabled first, then
  `systemctl daemon-reload`.
- **Rollback:** applying a previous commit. An optional `netplan try`-style
  confirm step could roll back automatically on a remote router.

## Native building blocks

- **systemd-networkd inside each namespace container:** `.netdev` for macvlan
  children, `.network` for addresses, routes, policy rules, forwarding,
  traffic control and the DHCP server. It has no firewall (only
  `IPMasquerade=`), so nftables rules are a separate `.nft` file loaded by a
  unit.
- **Netplan is not used inside namespaces:** it is a subset of networkd
  (no macvlan, DHCP server or forwarding). On the host it coexists: our
  `00-homerouter-*.network` files keep it from claiming router NICs.
- **Moving NICs into namespaces:** Podman/netavark has no host-device option,
  so a generated script run after the container starts moves each NIC with
  `ip link set dev <nic> netns <pid>` and renames it. udev `.link` files do
  not apply inside containers. Physical NICs return to the host automatically
  when a namespace is destroyed.
- **PPPoE:** neither Netplan nor networkd supports it. Use `pppd` with the
  `pppoe.so` plugin in the WAN namespace, managed by a unit. Consider MTU
  1508 on the physical NIC (RFC 4638) or MSS clamping. Credentials stay out
  of committed config.

## Module ideas (earlier, to revisit)

- **Root config** lists the enabled modules and holds shared facts such as
  interfaces, MAC addresses and subnets.
- **Modules** add their own config sections with defaults and validation, and
  may reference the root's shared facts. Modules do not load each other's
  code; they see one combined model.
- **Each module has its own installer** with desired-state behavior:
  - *Test*: compare rendered state with what is installed.
  - *Set*: apply only differences; restart a service only when its inputs
    changed.
  - The same installer handles first install and updates; an unchanged rerun
    does nothing.
- Function names carry their module (for example `Test-CoreConfig`) because
  dot-sourced functions share one scope.
- The root installer uses an explicit module list rather than scanning
  folders, so load order is predictable.

## Namespace model

- The router is a set of namespaces. Each has its own links, routing table,
  sysctls, netfilter rules and services.
- Each namespace is its own Podman Compose project with a systemd-based
  container.
- Config uses the native vocabulary of the underlying tools (ip, sysctl,
  nftables). No service-level abstractions such as DHCP in the config.
- The root config, `router-config.ps1` at the repository root, is a tree of
  function calls (a small DSL) rather than nested hashtables. Prototype only.

## Code layout

- Shared general-purpose PowerShell helpers are dot-sourced `.ps1` files
  (safe to load twice, no work at load time), following the PowerShell
  scripting guide from the gist.
- Modules such as `core` stay mostly self-sufficient; runtime containers
  package only the helpers they need.
- Pester tests live under `tests/`, mirroring source paths, named
  `{script}.Tests.ps1`.

## Testing

- Real behavior is tested mainly on test VMs: fresh install, unchanged rerun
  with no restarts, config change applied, and routed connectivity.
- GitHub Actions runs fast checks only: Pester tests for config validation and
  rendering, plus PSScriptAnalyzer.

## Open questions

1. Config style: plain hashtables, or helper functions such as
   `Add-Module 'work' { ... }`.
2. Restart ownership: per-module restarts, or the root collects changes and
   restarts Compose once (simpler while everything shares one Compose
   project).
3. VM deployment: git checkout inside the VM, or a host-side helper that
   pushes and runs over SSH or the 9p share.
4. YAML migration: drop `router-config.yaml` immediately or support both for a
   while.
5. Gist follow-ups: the core image uses PowerShell 7.5 while the guide
   requires 7.6; strict mode will expose existing bugs (for example an empty
   reservation list in `install.ps1`).

# HomeRouter project guidance

## Product and implementation goals

- Build a fast, low-latency Linux home router, primarily targeting Ubuntu 26.04.
- Keep the feature set intentionally small but configurable.
- Use PowerShell for project scripts and orchestration.
- Keep packet forwarding in the Linux kernel; use namespaces and netfilter for routing.
- Use rootful, daemonless Podman and systemd for service lifecycle and boot.
- Treat the root `router-config.yaml` as the declarative source of desired
  router state, similar to Netplan. `router-config.example.yaml` is the
  editable starter template; installation takes no router settings as
  PowerShell parameters.
- Keep generated Compose environment data under `/opt/homerouter/router/.env`;
  do not treat it as user configuration. Repeated installer runs must be
  idempotent: unchanged inputs must not restart the router, while changed
  config or deployment files must be reconciled.
- Systemd should boot a Podman Compose project whose main router container
  establishes the core routing namespace.
- The core routing namespace is the core container's own isolated Podman
  network namespace; do not create a nested `ip netns` for the core.
- Keep core routing files in `router/core/` and each spoke's files in its
  own directory under `router/spokes/`.

## Network architecture

- Use one core routing namespace and additional namespaces connected through
  macvlan adapters in bridge mode, with or without a physical parent adapter.
- Move the physical Emergency and work NICs into the core namespace. Attach the core,
  work-services container and host via bridge-mode macvlan interfaces; configure
  the host's static address and default route through core with systemd-networkd.
  Run systemd in work services. Do not configure Emergency internet on the host.
- Do not use veth pairs for these namespace connections.
- The initial lab has a dummy router VM with an Emergency NIC (internet supplied
  by QEMU) and a private work NIC/subnet. Prefer an optional BusyBox client
  container on the router VM's work macvlan network to verify routed internet;
  a second VM is not required if this works.
- Keep an Emergency network path available for recovery.

## VM test environment

- Reuse the existing `vm-console` repository and its `EFI shell console` session
  for VM creation and base images:
  - Repository: `DmitriySft/vm-console`
  - Session ID: `ad761f15-9227-48d2-af79-715b6a8cce4d`
  - Current checkout path: `/home/dmi/work/vm-console`
- Coordinate with that session for the minimal VM state, generic network
  attachment details, and QEMU snapshot/reset workflow. Do not copy its scripts
  or utilities into this repository. It is okay to invoke or inspect the scripts
  directly from `/home/dmi/work/vm-console`; ask the owning session to improve
  that tooling when a needed capability is missing. Keep HomeRouter installer,
  router configuration, and connectivity-test work in this repository; the
  vm-console session owns only console-managed VM tooling and base images.
- Production installation starts from a clone of this repository on the router
  VM, where users copy `router-config.example.yaml` to `router-config.yaml`,
  customize the YAML, and run `sudo pwsh ./install.ps1`. Do not make a
  host-side checkout or 9p mount a production prerequisite.
- The router test guest should include PowerShell 7 for running HomeRouter
  scripts. A read-only 9p share of this checkout is an optional development
  convenience for testing local changes in the VM. Write HomeRouter-specific
  PowerShell scripts for VM customization and use QEMU snapshots to speed up
  repeatable tests; the shared source is outside the VM disk snapshots.
- The router test runner accepts `-NatMac` (default `52:54:00:12:34:56`) and
  `-NetworkConfig /absolute/path/to/config.json`. Keep HomeRouter's test network
  config in this repo at `vm/router-network.json`; it adds the isolated work NIC
  (`52:54:00:12:34:11`). This JSON is only VM harness configuration; router
  settings remain in the single HomeRouter YAML. The optional read-only 9p
  share is mounted at `/mnt/homerouter` with tag `workspace` and rejects writes.
- For full QEMU snapshots, launch with `-FullSnapshots`. Before `savevm`, sync
  and unmount the 9p share, then enter the QEMU monitor with Ctrl+A, C. Restore
  using the same VM options plus `-FullSnapshots -LoadSnapshot <name>`. The
  host-side share is outside snapshots.
- The current router VM base is `/home/dmi/.local/share/vm-console/homerouter-test`.
  Use its `router-ready` offline checkpoint, which includes PowerShell 7.7.1,
  Git, curl, and Microsoft's update repository. The older `installed` checkpoint
  predates those tools. Wait for the vm-console session to hand over the VM
  before using it, and avoid it while that session is actively changing it.
  - A macvlan child on Emergency (`10.0.2.16/24`, gateway `10.0.2.2`) reached
    the QEMU gateway and received an HTTP 301 response from `1.1.1.1`. Two
    macvlan bridge namespaces on the work network also passed an IP-ping check.
  - Podman Compose and the core router container have been verified in the VM;
    the systemd unit is enabled and uses `network.target` so an isolated work
    NIC cannot block boot on `network-online.target`. A BusyBox client obtained
    a DHCP lease and reached the internet through the core.

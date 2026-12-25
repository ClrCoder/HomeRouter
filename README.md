# HomeRouter

HomeRouter is a fresh Linux router implementation targeting Ubuntu 26.04. The
packet path stays in the Linux kernel; PowerShell handles provisioning and
router setup.

## Initial topology

`router/core/` contains the core routing container, and
`router/spokes/work/` contains the work network-services container. Shared
Compose and host lifecycle files live directly under `router/`.

The rootful, daemonless Podman Compose project starts a core container and a
work-services container. The core container owns the routing namespace and
both physical NICs. Bridge-mode macvlan interfaces connect the core, work
services, and host to the work NIC without veth pairs. Emergency connects the
core to the upstream network; the host does not use it directly.

The core configures IPv4 forwarding and nftables. The work-services container
runs systemd and an ISC DHCP server. DHCP supplies the gateway, DNS server,
domain, dynamic addresses and optional reservations configured in the YAML.
The DNS server is advertised to clients; it is not hosted by this container.
The host work interface has a static networkd-managed address and a default
route through the core. The sample configuration does not expose host SSH:
use the VM console for bootstrap, or explicitly configure a port forward.
The commented example restricts SSH forwarding to the QEMU NAT gateway.

Forwarding, masquerading and optional TCP or UDP port forwards are configured
under `routing` in the YAML. Port forwards can restrict their source with
`sourceSubnet`; without it, all sources are allowed. The core validates and
applies its nftables tables as one transaction.

The repository includes a sample router configuration. Copy it to
`router-config.yaml`, then set the interface MAC addresses, subnet addressing,
DHCP settings, default route, forwarding, and masquerade policy for the target
router. The old `corp` and `lan` network names are now `work`; existing
configurations must be updated to match the example.

## Install and test

The router VM requires PowerShell 7, active systemd-networkd, and `apt-get`;
the installer adds Podman, its Compose provider, `iproute2`, and `ping` when
needed.

Clone this repository on the router VM, copy the sample config, customize it,
and run the installer as root:

```powershell
Copy-Item ./router-config.example.yaml ./router-config.yaml
# Edit router-config.yaml for the target router.
sudo pwsh ./install.ps1
```

The YAML file is the source of truth. The installer validates it, resolves
interface MAC addresses to current Linux interface names, writes the generated
Compose environment, and applies changed state. Re-running it is safe: unchanged
settings do not restart the router; changed settings are reconciled by restarting
the Compose service. It installs the PowerShell-Yaml parser, Podman, its Compose
provider, `iproute2`, and `iputils-ping` when needed.

Run the host route and ping check and optional BusyBox DHCP and internet test
on the router VM:

```powershell
sudo pwsh /opt/homerouter/test-internet.ps1
```

The VM setup is managed by the existing `vm-console` checkout and session
documented in [AGENTS.md](AGENTS.md). This is a development prototype, not
production-ready router software. The host service does not yet repair the
network if a container stops unexpectedly; restart `homerouter-compose.service`
after resolving the failure.

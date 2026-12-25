# HomeRouter

HomeRouter is a fresh Linux router implementation targeting Ubuntu 26.04. The
packet path stays in the Linux kernel; PowerShell handles provisioning and
router setup.

## Initial topology

The rootful, daemonless Podman Compose project starts a router container. Its
Podman-managed network namespace is the core routing namespace. Compose attaches
Emergency and corp macvlan interfaces in bridge mode directly to that namespace;
there is no nested `ip netns` and no veth pair.

The router container configures IPv4 forwarding and a minimal nftables forward
and masquerade policy. An optional BusyBox client container joins the corp
macvlan network to test that traffic reaches the internet through the router.
This avoids needing a second VM.

The default Emergency IP settings assume QEMU's default user-mode network:
`10.0.2.0/24`, gateway `10.0.2.2`, and router address `10.0.2.100`. The corp
test subnet defaults to `192.168.56.0/24`. Override these settings when invoking
the installer if the VM network differs.

## Install and test

The router VM requires PowerShell 7, systemd, and `apt-get`; the installer adds
Podman, its Compose provider, and `iproute2` when needed.

Clone and customize this repository on the router VM. Identify the Emergency
and corp NIC MAC addresses, then run the installer as root. The installer
resolves MAC addresses to the current guest interface names rather than
assuming PCI-based names:

```powershell
sudo pwsh ./install.ps1 -EmergencyMacAddress '<emergency-mac>' -CorpMacAddress 52:54:00:12:34:11
```

Replace `<emergency-mac>` with the MAC reported for the router VM's QEMU
user-mode NIC. The installer installs Podman, its Compose provider, and
`iproute2` when needed, then copies the Compose project to `/opt/homerouter`,
builds the router image, and enables `homerouter-compose.service`. It preserves
an existing `/opt/homerouter/router/.env`; use `-ForceConfiguration` only to
replace it with the supplied values. A 9p share from the development host is
optional and not part of the production installation workflow.

Run the optional BusyBox internet test on the router VM:

```powershell
sudo pwsh /opt/homerouter/test-internet.ps1
```

The VM setup is managed by the existing `vm-console` checkout and session
documented in [AGENTS.md](AGENTS.md). QEMU user-mode NAT with a macvlan child
has reached the QEMU gateway and an external HTTP service, and the Compose core
has started through systemd after VM boot. End-to-end Corp client forwarding
has not yet been validated; this is a development prototype, not production-ready
router software.

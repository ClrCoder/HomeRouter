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

The repository includes a sample router configuration. Copy it to
`router-config.yaml`, then set the interface MAC addresses, subnet addressing,
default route, forwarding, and masquerade policy for the target router.

## Install and test

The router VM requires PowerShell 7, systemd, and `apt-get`; the installer adds
Podman, its Compose provider, and `iproute2` when needed.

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
provider, and `iproute2` when needed.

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

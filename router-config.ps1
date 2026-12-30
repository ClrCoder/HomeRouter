# HomeRouter root config: prototype syntax, not wired to any installer yet.
#
# The config is a tree of function calls. Loading it only builds the desired
# model; module installers later compare that model with the system and
# apply the differences.
#
# Each Namespace is its own Podman Compose project with a systemd-based
# container. Settings use the native vocabulary of the underlying tools
# (ip, sysctl, nftables) rather than HomeRouter-specific abstractions.

Namespace core {
    # Physical NICs are found by MAC address, moved into the namespace and
    # renamed so the rest of the config never depends on kernel names.
    Nic emergency -MacAddress '52:54:00:12:34:56' {
        Address '10.0.2.100/24'
    }

    # The work NIC is only a parent: in macvlan bridge mode the parent cannot
    # talk to its children, so the core uses its own macvlan child.
    Nic work-uplink -MacAddress '52:54:00:12:34:11'
    Macvlan work -Parent work-uplink {
        Address '192.168.56.1/24'
    }

    Route default -Via '10.0.2.2' -Device emergency

    Sysctl 'net.ipv4.ip_forward' 1

    # The module owns this table and replaces it atomically.
    Nftables @'
table ip core {
    chain forward {
        type filter hook forward priority filter; policy drop;
        ct state established,related accept
        iifname "work" oifname "emergency" accept
    }
    chain postrouting {
        type nat hook postrouting priority srcnat;
        oifname "emergency" masquerade
    }
}
'@

    Container -Build 'router/core'
}

#!/bin/sh
set -eu

case "$1" in
    bound|renew)
        if [ "${router:-}" != "$WORK_ROUTER_ADDRESS" ]; then
            echo "Unexpected DHCP gateway: ${router:-missing}" >&2
            exit 1
        fi
        ip address flush dev "$interface"
        ip address add "$ip/$WORK_PREFIX" dev "$interface"
        ip route replace default via "$router" dev "$interface"
        echo "DHCP domain: ${domain:-missing}; DNS: ${dns:-missing}"
        ;;
esac

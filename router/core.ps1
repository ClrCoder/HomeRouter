$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true

function Get-InterfaceByAddress {
    param(
        [Parameter(Mandatory)]
        [string]$Address
    )

    $links = (& ip -j address show) | ConvertFrom-Json
    foreach ($link in $links) {
        foreach ($addressInfo in $link.addr_info) {
            if ($addressInfo.family -eq 'inet' -and $addressInfo.local -eq $Address) {
                return $link.ifname
            }
        }
    }

    throw "No interface has IPv4 address $Address."
}

$emergencyInterface = Get-InterfaceByAddress $env:EMERGENCY_ROUTER_ADDRESS
$corpInterface = Get-InterfaceByAddress $env:CORP_ROUTER_ADDRESS
if ($emergencyInterface -eq $corpInterface) {
    throw 'Emergency and corp addresses must be assigned to different interfaces.'
}

& ip link set dev $emergencyInterface up
& ip link set dev $corpInterface up
& ip route replace default via $env:EMERGENCY_GATEWAY dev $emergencyInterface

$nftTables = & nft list tables
if ($nftTables -match '(?m)^table ip homerouter$') {
    & nft delete table ip homerouter
}
if ($nftTables -match '(?m)^table ip homerouter_nat$') {
    & nft delete table ip homerouter_nat
}

& nft add table ip homerouter
& nft add chain ip homerouter forward '{ type filter hook forward priority filter; policy drop; }'
& nft add rule ip homerouter forward iifname $corpInterface oifname $emergencyInterface accept
& nft add rule ip homerouter forward iifname $emergencyInterface oifname $corpInterface ct state established,related accept
& nft add table ip homerouter_nat
& nft add chain ip homerouter_nat postrouting '{ type nat hook postrouting priority srcnat; }'
& nft add rule ip homerouter_nat postrouting oifname $emergencyInterface masquerade

$namespace = (& readlink /proc/self/ns/net).Trim()
Write-Output "Core routing namespace started: $namespace"
& ip -brief link
& ip route show
& nft list ruleset

while ($true) {
    Start-Sleep -Seconds 3600
}

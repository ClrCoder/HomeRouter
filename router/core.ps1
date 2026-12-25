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

$networkAddresses = @{
    emergency = $env:EMERGENCY_ROUTER_ADDRESS
    corp = $env:CORP_ROUTER_ADDRESS
}

$networkInterfaces = @{}
foreach ($networkName in $networkAddresses.Keys) {
    $networkInterfaces[$networkName] = Get-InterfaceByAddress $networkAddresses[$networkName]
    & ip link set dev $networkInterfaces[$networkName] up
}
if ($networkInterfaces.emergency -eq $networkInterfaces.corp) {
    throw 'Emergency and corp addresses must be assigned to different interfaces.'
}

$defaultInterface = $env:ROUTER_DEFAULT_INTERFACE
if (-not $networkInterfaces.ContainsKey($defaultInterface)) {
    throw "Unknown routing.defaultInterface '$defaultInterface'."
}
& ip -4 route flush default
& ip -4 route replace default via $env:ROUTER_DEFAULT_GATEWAY dev $networkInterfaces[$defaultInterface]

$nftTables = & nft list tables
if ($nftTables -match '(?m)^table ip homerouter$') {
    & nft delete table ip homerouter
}
if ($nftTables -match '(?m)^table ip homerouter_nat$') {
    & nft delete table ip homerouter_nat
}

& nft add table ip homerouter
& nft add chain ip homerouter forward '{ type filter hook forward priority filter; policy drop; }'
foreach ($forwardRule in @($env:ROUTER_FORWARD_RULES -split ',' | Where-Object { $_ })) {
    $interfaces = $forwardRule.Split(':')
    if ($interfaces.Count -ne 2 -or
        -not $networkInterfaces.ContainsKey($interfaces[0]) -or
        -not $networkInterfaces.ContainsKey($interfaces[1]) -or
        $interfaces[0] -eq $interfaces[1]) {
        throw "Invalid forwarding rule '$forwardRule'."
    }
    $incomingInterface = $networkInterfaces[$interfaces[0]]
    $outgoingInterface = $networkInterfaces[$interfaces[1]]
    & nft add rule ip homerouter forward iifname $incomingInterface oifname $outgoingInterface accept
    & nft add rule ip homerouter forward iifname $outgoingInterface oifname $incomingInterface ct state established,related accept
}
& nft add table ip homerouter_nat
& nft add chain ip homerouter_nat postrouting '{ type nat hook postrouting priority srcnat; }'
foreach ($networkName in @($env:ROUTER_MASQUERADE_INTERFACES -split ',' | Where-Object { $_ })) {
    if (-not $networkInterfaces.ContainsKey($networkName)) {
        throw "Unknown masquerade interface '$networkName'."
    }
    & nft add rule ip homerouter_nat postrouting oifname $networkInterfaces[$networkName] masquerade
}

$namespace = (& readlink /proc/self/ns/net).Trim()
Write-Output "Core routing namespace started: $namespace"
& ip -brief link
& ip route show
& nft list ruleset

while ($true) {
    Start-Sleep -Seconds 3600
}

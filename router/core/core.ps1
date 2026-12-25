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

    return $null
}

$networkAddresses = @{
    emergency = $env:EMERGENCY_ROUTER_ADDRESS
    work = $env:WORK_ROUTER_ADDRESS
}

$networkInterfaces = @{}
foreach ($networkName in $networkAddresses.Keys) {
    $interface = $null
    for ($attempt = 0; $attempt -lt 90 -and -not $interface; $attempt++) {
        $interface = Get-InterfaceByAddress $networkAddresses[$networkName]
        if (-not $interface) {
            Start-Sleep -Seconds 1
        }
    }
    if (-not $interface) {
        throw "No interface has IPv4 address $($networkAddresses[$networkName])."
    }
    $networkInterfaces[$networkName] = $interface
    & ip link set dev $networkInterfaces[$networkName] up
}
if ($networkInterfaces.emergency -eq $networkInterfaces.work) {
    throw 'Emergency and work addresses must be assigned to different interfaces.'
}

$defaultInterface = $env:ROUTER_DEFAULT_INTERFACE
if (-not $networkInterfaces.ContainsKey($defaultInterface)) {
    throw "Unknown routing.defaultInterface '$defaultInterface'."
}
& ip -4 route flush default
& ip -4 route replace default via $env:ROUTER_DEFAULT_GATEWAY dev $networkInterfaces[$defaultInterface]

$nftTables = & nft list tables
$nftRules = [System.Collections.Generic.List[string]]::new()
if ($nftTables -match '(?m)^table ip homerouter$') {
    $nftRules.Add('delete table ip homerouter')
}
if ($nftTables -match '(?m)^table ip homerouter_nat$') {
    $nftRules.Add('delete table ip homerouter_nat')
}

$nftRules.Add('add table ip homerouter')
$nftRules.Add('add chain ip homerouter forward { type filter hook forward priority filter; policy drop; }')
$nftRules.Add('add table ip homerouter_nat')
$nftRules.Add('add chain ip homerouter_nat prerouting { type nat hook prerouting priority dstnat; policy accept; }')
$nftRules.Add('add chain ip homerouter_nat postrouting { type nat hook postrouting priority srcnat; policy accept; }')

function Get-NftInterfaceName {
    param([string]$Name)
    return '"' + $Name.Replace('\', '\\').Replace('"', '\"') + '"'
}

foreach ($forwardRule in @($env:ROUTER_FORWARD_RULES -split ',' | Where-Object { $_ })) {
    $interfaces = $forwardRule.Split(':')
    if ($interfaces.Count -ne 2 -or
        -not $networkInterfaces.ContainsKey($interfaces[0]) -or
        -not $networkInterfaces.ContainsKey($interfaces[1]) -or
        $interfaces[0] -eq $interfaces[1]) {
        throw "Invalid forwarding rule '$forwardRule'."
    }
    $incomingInterface = Get-NftInterfaceName $networkInterfaces[$interfaces[0]]
    $outgoingInterface = Get-NftInterfaceName $networkInterfaces[$interfaces[1]]
    $nftRules.Add("add rule ip homerouter forward iifname $incomingInterface oifname $outgoingInterface accept")
    $nftRules.Add("add rule ip homerouter forward iifname $outgoingInterface oifname $incomingInterface ct state established,related accept")
}
foreach ($networkName in @($env:ROUTER_MASQUERADE_INTERFACES -split ',' | Where-Object { $_ })) {
    if (-not $networkInterfaces.ContainsKey($networkName)) {
        throw "Unknown masquerade interface '$networkName'."
    }
    $outgoingInterface = Get-NftInterfaceName $networkInterfaces[$networkName]
    $nftRules.Add("add rule ip homerouter_nat postrouting oifname $outgoingInterface masquerade")
}
foreach ($portForward in @($env:ROUTER_PORT_FORWARDS -split ',' | Where-Object { $_ })) {
    $parts = $portForward.Split(':')
    if ($parts.Count -ne 7 -or -not $networkInterfaces.ContainsKey($parts[0]) -or
        -not $networkInterfaces.ContainsKey($parts[1]) -or $parts[0] -eq $parts[1] -or
        $parts[2] -cnotin @('tcp', 'udp') -or $parts[3] -notmatch '^[0-9]{1,5}$' -or
        $parts[5] -notmatch '^[0-9]{1,5}$' -or [int]$parts[3] -lt 1 -or [int]$parts[3] -gt 65535 -or
        [int]$parts[5] -lt 1 -or [int]$parts[5] -gt 65535) {
        throw "Invalid port forward '$portForward'."
    }
    $destinationIp = $null
    $sourceIp = $null
    $sourceParts = $parts[6].Split('/')
    $sourcePrefix = 0
    if (-not [System.Net.IPAddress]::TryParse($parts[4], [ref]$destinationIp) -or
        $destinationIp.AddressFamily -ne [System.Net.Sockets.AddressFamily]::InterNetwork -or
        $destinationIp.ToString() -cne $parts[4] -or $sourceParts.Count -ne 2 -or
        -not [System.Net.IPAddress]::TryParse($sourceParts[0], [ref]$sourceIp) -or
        $sourceIp.AddressFamily -ne [System.Net.Sockets.AddressFamily]::InterNetwork -or
        $sourceIp.ToString() -cne $sourceParts[0] -or
        -not [int]::TryParse($sourceParts[1], [ref]$sourcePrefix) -or
        $sourcePrefix -lt 0 -or $sourcePrefix -gt 32) {
        throw "Invalid addresses in port forward '$portForward'."
    }
    $incomingInterface = Get-NftInterfaceName $networkInterfaces[$parts[0]]
    $outgoingInterface = Get-NftInterfaceName $networkInterfaces[$parts[1]]
    $protocol = $parts[2]
    $listenPort = [int]$parts[3]
    $destinationAddress = $parts[4]
    $destinationPort = [int]$parts[5]
    $sourceSubnet = '{0}/{1}' -f $sourceIp, $sourcePrefix
    $nftRules.Add("add rule ip homerouter_nat prerouting iifname $incomingInterface ip saddr $sourceSubnet $protocol dport $listenPort dnat to ${destinationAddress}:$destinationPort")
    $nftRules.Add("add rule ip homerouter forward iifname $incomingInterface oifname $outgoingInterface ip saddr $sourceSubnet ip daddr $destinationAddress $protocol dport $destinationPort ct status dnat accept")
    $nftRules.Add("add rule ip homerouter forward iifname $outgoingInterface oifname $incomingInterface ct state established,related accept")
}

$rulesPath = [System.IO.Path]::GetTempFileName()
try {
    [System.IO.File]::WriteAllLines($rulesPath, $nftRules, [System.Text.UTF8Encoding]::new($false))
    & nft --check --file $rulesPath
    & nft --file $rulesPath
}
finally {
    Remove-Item -LiteralPath $rulesPath -Force
}

$namespace = (& readlink /proc/self/ns/net).Trim()
Write-Output "Core routing namespace started: $namespace"
& ip -brief link
& ip route show
& nft list ruleset

while ($true) {
    Start-Sleep -Seconds 3600
}

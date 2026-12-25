$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true

function Assert-IPv4Address {
    param(
        [Parameter(Mandatory)]
        [string]$Address,
        [Parameter(Mandatory)]
        [string]$Name
    )

    $parsed = $null
    if (-not [System.Net.IPAddress]::TryParse($Address, [ref]$parsed) -or
        $parsed.AddressFamily -ne [System.Net.Sockets.AddressFamily]::InterNetwork -or
        $parsed.ToString() -ne $Address) {
        throw "$Name must be a canonical IPv4 address."
    }
}

function Assert-IPv4Subnet {
    param(
        [Parameter(Mandatory)]
        [string]$Subnet,
        [Parameter(Mandatory)]
        [string]$Name
    )

    $parts = $Subnet.Split('/')
    $prefixLength = 0
    if ($parts.Count -ne 2 -or
        -not [int]::TryParse($parts[1], [ref]$prefixLength) -or
        $prefixLength -lt 0 -or $prefixLength -gt 32) {
        throw "$Name must be an IPv4 CIDR subnet."
    }
    Assert-IPv4Address -Address $parts[0] -Name "$Name network address"

    $networkBytes = [System.Net.IPAddress]::Parse($parts[0]).GetAddressBytes()
    for ($index = 0; $index -lt 4; $index++) {
        $bits = [Math]::Min(8, [Math]::Max(0, $prefixLength - (8 * $index)))
        $mask = if ($bits -eq 0) { 0 } else { (0xff -shl (8 - $bits)) -band 0xff }
        if (($networkBytes[$index] -band ((-bnot $mask) -band 0xff)) -ne 0) {
            throw "$Name must use the canonical network address for its prefix."
        }
    }
}

function Test-IPv4AddressInSubnet {
    param(
        [Parameter(Mandatory)]
        [string]$Address,
        [Parameter(Mandatory)]
        [string]$Subnet
    )

    $parts = $Subnet.Split('/')
    $prefixLength = [int]$parts[1]
    $addressBytes = [System.Net.IPAddress]::Parse($Address).GetAddressBytes()
    $networkBytes = [System.Net.IPAddress]::Parse($parts[0]).GetAddressBytes()

    for ($index = 0; $index -lt 4; $index++) {
        $bits = [Math]::Min(8, [Math]::Max(0, $prefixLength - (8 * $index)))
        if ($bits -eq 0) {
            continue
        }
        $mask = (0xff -shl (8 - $bits)) -band 0xff
        if (($addressBytes[$index] -band $mask) -ne ($networkBytes[$index] -band $mask)) {
            return $false
        }
    }
    return $true
}

function Test-IPv4SubnetsOverlap {
    param(
        [Parameter(Mandatory)]
        [string]$FirstSubnet,
        [Parameter(Mandatory)]
        [string]$SecondSubnet
    )

    $firstNetwork = $FirstSubnet.Split('/')[0]
    $secondNetwork = $SecondSubnet.Split('/')[0]
    return (Test-IPv4AddressInSubnet $firstNetwork $SecondSubnet) -or
        (Test-IPv4AddressInSubnet $secondNetwork $FirstSubnet)
}

function ConvertTo-IPv4Number {
    param([Parameter(Mandatory)][string]$Address)

    $bytes = [System.Net.IPAddress]::Parse($Address).GetAddressBytes()
    return ([long]$bytes[0] * 16777216) + ([long]$bytes[1] * 65536) +
        ([long]$bytes[2] * 256) + [long]$bytes[3]
}

function Get-RequiredValue {
    param(
        [Parameter(Mandatory)]
        [System.Collections.IDictionary]$Object,
        [Parameter(Mandatory)]
        [string]$Name,
        [Parameter(Mandatory)]
        [string]$Path
    )

    if (-not $Object.Contains($Name)) {
        throw "Missing required configuration value '$Path'."
    }
    $value = $Object[$Name]
    if ($null -eq $value -or
        ($value -is [string] -and [string]::IsNullOrWhiteSpace($value))) {
        throw "Configuration value '$Path' cannot be empty."
    }
    return $value
}

function Assert-AllowedKeys {
    param(
        [Parameter(Mandatory)]
        [System.Collections.IDictionary]$Object,
        [Parameter(Mandatory)]
        [string[]]$Allowed,
        [Parameter(Mandatory)]
        [string]$Path
    )

    foreach ($key in $Object.Keys) {
        if ($key -notin $Allowed) {
            throw "Unknown configuration value '$Path.$key'."
        }
    }
}

function Copy-FileIfChanged {
    param(
        [Parameter(Mandatory)]
        [string]$Source,
        [Parameter(Mandatory)]
        [string]$Destination
    )

    if ((Test-Path -LiteralPath $Destination -PathType Leaf) -and
        (Get-FileHash -LiteralPath $Source -Algorithm SHA256).Hash -eq
        (Get-FileHash -LiteralPath $Destination -Algorithm SHA256).Hash) {
        return $false
    }

    $destinationDirectory = Split-Path -Parent $Destination
    New-Item -ItemType Directory -Path $destinationDirectory -Force | Out-Null
    Copy-Item -LiteralPath $Source -Destination $Destination -Force
    return $true
}

if (-not $IsLinux) {
    throw 'HomeRouter installation requires Linux.'
}

if ([Environment]::UserName -ne 'root') {
    throw 'Run this installer as root.'
}

$configurationPath = Join-Path $PSScriptRoot 'router-config.yaml'
if (-not (Test-Path -LiteralPath $configurationPath -PathType Leaf)) {
    throw "Missing '$configurationPath'. Copy router-config.example.yaml to router-config.yaml, edit it, then rerun install.ps1."
}

foreach ($commandName in @('systemctl', 'apt-get')) {
    if (-not (Get-Command $commandName -ErrorAction SilentlyContinue)) {
        throw "Required command '$commandName' is not installed."
    }
}

if (-not (Get-Module -ListAvailable -Name powershell-yaml)) {
    if (-not (Get-Command Install-Module -ErrorAction SilentlyContinue)) {
        throw "The PowerShell-Yaml module is required to read '$configurationPath', but Install-Module is unavailable."
    }
    Install-Module -Name powershell-yaml -Repository PSGallery -Scope AllUsers -Force
}
Import-Module powershell-yaml -ErrorAction Stop

try {
    $configuration = Get-Content -LiteralPath $configurationPath -Raw | ConvertFrom-Yaml
}
catch {
    throw "Could not parse '$configurationPath' as YAML: $($_.Exception.Message)"
}

if ($configuration -isnot [System.Collections.IDictionary]) {
    throw 'The router configuration must be a YAML mapping.'
}
Assert-AllowedKeys $configuration @('interfaces', 'routing') 'root'

$configuredInterfaces = Get-RequiredValue $configuration 'interfaces' 'interfaces'
$routing = Get-RequiredValue $configuration 'routing' 'routing'
if ($configuredInterfaces -isnot [System.Collections.IDictionary] -or
    $routing -isnot [System.Collections.IDictionary]) {
    throw "'interfaces' and 'routing' must be YAML mappings."
}

$networkNames = @('emergency', 'work')
Assert-AllowedKeys $configuredInterfaces $networkNames 'interfaces'
Assert-AllowedKeys $routing @('defaultInterface', 'forward', 'masquerade', 'portForwards') 'routing'
$networks = [ordered]@{}
foreach ($networkName in $networkNames) {
    $network = Get-RequiredValue $configuredInterfaces $networkName "interfaces.$networkName"
    if ($network -isnot [System.Collections.IDictionary]) {
        throw "Configuration value 'interfaces.$networkName' must be a YAML mapping."
    }
    $allowedNetworkKeys = if ($networkName -eq 'emergency') {
        @('macAddress', 'subnet', 'address', 'gateway')
    }
    else {
        @('macAddress', 'subnet', 'address', 'hostAddress', 'servicesAddress', 'dhcp')
    }
    Assert-AllowedKeys $network $allowedNetworkKeys "interfaces.$networkName"

    $macAddress = [string](Get-RequiredValue $network 'macAddress' "interfaces.$networkName.macAddress")
    if ($macAddress -notmatch '^(?:[0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}$') {
        throw "Configuration value 'interfaces.$networkName.macAddress' must be a MAC address."
    }
    $subnet = [string](Get-RequiredValue $network 'subnet' "interfaces.$networkName.subnet")
    $address = [string](Get-RequiredValue $network 'address' "interfaces.$networkName.address")
    Assert-IPv4Subnet -Subnet $subnet -Name "interfaces.$networkName.subnet"
    Assert-IPv4Address -Address $address -Name "interfaces.$networkName.address"
    if (-not (Test-IPv4AddressInSubnet $address $subnet)) {
        throw "Address '$address' must belong to subnet '$subnet'."
    }

    $gateway = ''
    if ($networkName -eq 'emergency' -and $network.Contains('gateway')) {
        $gateway = [string]$network['gateway']
        Assert-IPv4Address -Address $gateway -Name "interfaces.$networkName.gateway"
        if (-not (Test-IPv4AddressInSubnet $gateway $subnet) -or $gateway -eq $address) {
            throw "Gateway '$gateway' must be a distinct address in subnet '$subnet'."
        }
    }

    $networks[$networkName] = [PSCustomObject]@{
        macAddress = $macAddress.ToLowerInvariant()
        subnet = $subnet
        address = $address
        gateway = $gateway
    }
}

if ($networks.emergency.macAddress -eq $networks.work.macAddress) {
    throw 'Emergency and work must use different MAC addresses.'
}
if ($networks.emergency.address -eq $networks.work.address) {
    throw 'Emergency and work must use different router addresses.'
}
if (Test-IPv4SubnetsOverlap $networks.emergency.subnet $networks.work.subnet) {
    throw 'Emergency and work subnets must not overlap.'
}
if ([string]::IsNullOrWhiteSpace($networks.emergency.gateway)) {
    throw "Configuration value 'interfaces.emergency.gateway' is required."
}

$workConfig = $configuredInterfaces.work
$prefixLength = [int]$networks.work.subnet.Split('/')[1]
if ($prefixLength -lt 1 -or $prefixLength -gt 30) {
    throw 'The WORK subnet prefix must be between 1 and 30.'
}
$networkNumber = ConvertTo-IPv4Number $networks.work.subnet.Split('/')[0]
$broadcastNumber = $networkNumber + [long][Math]::Pow(2, 32 - $prefixLength) - 1
$hostAddress = [string](Get-RequiredValue $workConfig 'hostAddress' 'interfaces.work.hostAddress')
$servicesAddress = [string](Get-RequiredValue $workConfig 'servicesAddress' 'interfaces.work.servicesAddress')
$dhcp = Get-RequiredValue $workConfig 'dhcp' 'interfaces.work.dhcp'
if ($dhcp -isnot [System.Collections.IDictionary]) {
    throw 'interfaces.work.dhcp must be a YAML mapping.'
}
Assert-AllowedKeys $dhcp @('rangeStart', 'rangeEnd', 'domain', 'dnsServer', 'reservations') 'interfaces.work.dhcp'
$rangeStart = [string](Get-RequiredValue $dhcp 'rangeStart' 'interfaces.work.dhcp.rangeStart')
$rangeEnd = [string](Get-RequiredValue $dhcp 'rangeEnd' 'interfaces.work.dhcp.rangeEnd')
$dnsServer = [string](Get-RequiredValue $dhcp 'dnsServer' 'interfaces.work.dhcp.dnsServer')
$domain = [string](Get-RequiredValue $dhcp 'domain' 'interfaces.work.dhcp.domain')
Assert-IPv4Address $dnsServer 'interfaces.work.dhcp.dnsServer'
if ($domain.Length -gt 253 -or $domain -notmatch '^(?=.{1,253}$)([a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?\.)*[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?$') {
    throw 'interfaces.work.dhcp.domain must be a DNS domain name.'
}
$workAddresses = @($networks.work.address, $hostAddress, $servicesAddress, $rangeStart, $rangeEnd)
foreach ($address in $workAddresses) {
    Assert-IPv4Address $address 'WORK address'
    $number = ConvertTo-IPv4Number $address
    if ($number -le $networkNumber -or $number -ge $broadcastNumber) {
        throw "WORK address '$address' must be a usable address in '$($networks.work.subnet)'."
    }
}
if (@($networks.work.address, $hostAddress, $servicesAddress | Select-Object -Unique).Count -ne 3) {
    throw 'The WORK router, host and services addresses must be distinct.'
}
$startNumber = ConvertTo-IPv4Number $rangeStart
$endNumber = ConvertTo-IPv4Number $rangeEnd
if ($startNumber -gt $endNumber) {
    throw 'The DHCP range start must not exceed its end.'
}
foreach ($address in @($networks.work.address, $hostAddress, $servicesAddress)) {
    $number = ConvertTo-IPv4Number $address
    if ($number -ge $startNumber -and $number -le $endNumber) {
        throw "Static WORK address '$address' overlaps the DHCP range."
    }
}
$reservations = @()
$reservedAddresses = @()
$reservedMacs = @()
if ($dhcp.Contains('reservations')) {
    foreach ($reservation in @($dhcp.reservations)) {
        if ($reservation -isnot [System.Collections.IDictionary]) {
            throw 'Each DHCP reservation must be a mapping.'
        }
        Assert-AllowedKeys $reservation @('name', 'macAddress', 'address') 'interfaces.work.dhcp.reservations'
        $name = [string](Get-RequiredValue $reservation 'name' 'reservation.name')
        $mac = [string](Get-RequiredValue $reservation 'macAddress' 'reservation.macAddress')
        $address = [string](Get-RequiredValue $reservation 'address' 'reservation.address')
        if ($name -notmatch '^[A-Za-z0-9][A-Za-z0-9-]*$' -or
            $mac -notmatch '^(?:[0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}$') {
            throw "Invalid DHCP reservation name or MAC address: '$name'."
        }
        Assert-IPv4Address $address 'reservation.address'
        $number = ConvertTo-IPv4Number $address
        if ($number -le $networkNumber -or $number -ge $broadcastNumber -or
            ($number -ge $startNumber -and $number -le $endNumber) -or
            $address -in @($networks.work.address, $hostAddress, $servicesAddress) -or
            $address -in $reservedAddresses -or $mac -in $reservedMacs -or
            $name -in @($reservations.name)) {
            throw "DHCP reservation '$name' has a duplicate, unavailable, or out-of-subnet address or MAC."
        }
        $reservedAddresses += $address
        $reservedMacs += $mac
        $reservations += [PSCustomObject]@{ name = $name; macAddress = $mac; address = $address }
    }
}

$defaultInterface = [string](Get-RequiredValue $routing 'defaultInterface' 'routing.defaultInterface')
if ($defaultInterface -notin $networkNames -or
    [string]::IsNullOrWhiteSpace($networks[$defaultInterface].gateway)) {
    throw "routing.defaultInterface must name an interface with a configured gateway."
}

$forwardRules = @()
if ($routing.Contains('forward')) {
    foreach ($rule in @($routing['forward'])) {
        if ($rule -isnot [System.Collections.IDictionary]) {
            throw 'Each routing.forward entry must be a YAML mapping with from and to values.'
        }
        Assert-AllowedKeys $rule @('from', 'to') 'routing.forward'
        $from = [string](Get-RequiredValue $rule 'from' 'routing.forward.from')
        $to = [string](Get-RequiredValue $rule 'to' 'routing.forward.to')
        if ($from -notin $networkNames -or $to -notin $networkNames -or $from -eq $to) {
            throw "Forwarding rule '$from -> $to' must name two different configured interfaces."
        }
        $forwardRule = '{0}:{1}' -f $from, $to
        if ($forwardRule -in $forwardRules) {
            throw "Duplicate forwarding rule '$from -> $to'."
        }
        $forwardRules += $forwardRule
    }
}

$masqueradeInterfaces = @()
if ($routing.Contains('masquerade')) {
    foreach ($networkName in @($routing['masquerade'])) {
        $networkName = [string]$networkName
        if ($networkName -notin $networkNames) {
            throw "routing.masquerade entry '$networkName' is not a configured interface."
        }
        if ($networkName -in $masqueradeInterfaces) {
            throw "Duplicate routing.masquerade entry '$networkName'."
        }
        $masqueradeInterfaces += $networkName
    }
}

$portForwards = @()
$portForwardKeys = @()
if ($routing.Contains('portForwards')) {
    foreach ($rule in @($routing.portForwards)) {
        if ($rule -isnot [System.Collections.IDictionary]) {
            throw 'Each routing.portForwards entry must be a YAML mapping.'
        }
        Assert-AllowedKeys $rule @('from', 'to', 'protocol', 'port', 'destinationAddress', 'destinationPort', 'sourceSubnet') 'routing.portForwards'
        $from = [string](Get-RequiredValue $rule 'from' 'routing.portForwards.from')
        $to = [string](Get-RequiredValue $rule 'to' 'routing.portForwards.to')
        $protocol = [string](Get-RequiredValue $rule 'protocol' 'routing.portForwards.protocol')
        $portText = [string](Get-RequiredValue $rule 'port' 'routing.portForwards.port')
        $destinationPortText = [string](Get-RequiredValue $rule 'destinationPort' 'routing.portForwards.destinationPort')
        $destinationAddress = [string](Get-RequiredValue $rule 'destinationAddress' 'routing.portForwards.destinationAddress')
        $sourceSubnet = if ($rule.Contains('sourceSubnet')) {
            [string](Get-RequiredValue $rule 'sourceSubnet' 'routing.portForwards.sourceSubnet')
        } else {
            '0.0.0.0/0'
        }
        if ($from -notin $networkNames -or $to -notin $networkNames -or $from -eq $to) {
            throw 'Port forwards must name two different configured interfaces.'
        }
        if ($protocol -cnotin @('tcp', 'udp')) {
            throw 'Port forward protocol must be tcp or udp.'
        }
        foreach ($value in @($portText, $destinationPortText)) {
            if ($value -notmatch '^[0-9]{1,5}$' -or [int]$value -lt 1 -or [int]$value -gt 65535) {
                throw 'Port forward ports must be integers between 1 and 65535.'
            }
        }
        Assert-IPv4Address $destinationAddress 'routing.portForwards.destinationAddress'
        Assert-IPv4Subnet $sourceSubnet 'routing.portForwards.sourceSubnet'
        $destinationPrefix = [int]$networks[$to].subnet.Split('/')[1]
        $destinationNetwork = ConvertTo-IPv4Number $networks[$to].subnet.Split('/')[0]
        $destinationBroadcast = $destinationNetwork + [long][Math]::Pow(2, 32 - $destinationPrefix) - 1
        $destinationNumber = ConvertTo-IPv4Number $destinationAddress
        if ($destinationNumber -le $destinationNetwork -or $destinationNumber -ge $destinationBroadcast -or
            $destinationAddress -eq $networks[$to].address) {
            throw "Port forward destination '$destinationAddress' must be a usable non-router address on '$to'."
        }
        $key = '{0}:{1}:{2}' -f $from, $protocol, [int]$portText
        if ($key -in $portForwardKeys) {
            throw "Duplicate port forward '$key'."
        }
        $portForwardKeys += $key
        $portForwards += '{0}:{1}:{2}:{3}:{4}:{5}:{6}' -f $from, $to, $protocol,
            [int]$portText, $destinationAddress, [int]$destinationPortText, $sourceSubnet
    }
}

if (-not (Get-Command apt-get -ErrorAction SilentlyContinue)) {
    throw 'Required command apt-get is not installed.'
}

$missingPackages = @()
if (-not (Get-Command podman -ErrorAction SilentlyContinue)) {
    $missingPackages += 'podman'
}
if (-not (Get-Command podman-compose -ErrorAction SilentlyContinue)) {
    $missingPackages += 'podman-compose'
}
if (-not (Get-Command ip -ErrorAction SilentlyContinue)) {
    $missingPackages += 'iproute2'
}
if (-not (Get-Command ping -ErrorAction SilentlyContinue)) {
    $missingPackages += 'iputils-ping'
}
if ($missingPackages.Count -gt 0) {
    & apt-get update
    & apt-get install --yes $missingPackages
}

& podman compose version | Out-Null
$networkdState = (& systemctl is-active systemd-networkd.service 2>&1)
if ($networkdState -ne 'active') {
    throw 'systemd-networkd must be active to configure the host WORK interface.'
}
$links = (& ip -j link show) | ConvertFrom-Json
$runningContainers = & podman ps --format '{{.Names}}'
foreach ($containerName in @('homerouter-core', 'homerouter-gateway')) {
    if ($runningContainers -contains $containerName) {
        $coreLinks = (& podman exec $containerName ip -j link show) | ConvertFrom-Json
        $links = @($links) + @($coreLinks)
    }
}
$parentInterfaces = @{}
foreach ($networkName in $networkNames) {
    $macAddress = $networks[$networkName].macAddress
    $matches = @($links | Where-Object {
        -not [string]::IsNullOrWhiteSpace($_.address) -and
        $_.address.ToLowerInvariant() -eq $macAddress
    })
    if ($matches.Count -ne 1) {
        throw "Expected one interface with $networkName MAC $macAddress; found $($matches.Count)."
    }
    $parentInterfaces[$networkName] = $matches[0].ifname
}
if ($parentInterfaces.emergency -eq $parentInterfaces.work) {
    throw 'Emergency and work MAC addresses must identify different interfaces.'
}

$projectRoot = $PSScriptRoot
$sourceRouter = Join-Path $projectRoot 'router'
$installRoot = '/opt/homerouter'
$installRouter = Join-Path $installRoot 'router'
$envFile = Join-Path $installRouter '.env'
$serviceSource = Join-Path $sourceRouter 'homerouter-compose.service'
$serviceDestination = '/etc/systemd/system/homerouter-compose.service'
$networkdDestination = '/etc/systemd/network/10-homerouter-work-host.network'
$dhcpDestination = Join-Path $installRouter 'dhcpd.conf'

$forwardRuleValue = $forwardRules -join ','
$masqueradeValue = $masqueradeInterfaces -join ','
$envContent = @(
    "EMERGENCY_PARENT=$($parentInterfaces.emergency)"
    "EMERGENCY_SUBNET=$($networks.emergency.subnet)"
    "EMERGENCY_GATEWAY=$($networks.emergency.gateway)"
    "EMERGENCY_ROUTER_ADDRESS=$($networks.emergency.address)"
    "EMERGENCY_PREFIX=$($networks.emergency.subnet.Split('/')[1])"
    "WORK_PARENT=$($parentInterfaces.work)"
    "WORK_SUBNET=$($networks.work.subnet)"
    "WORK_ROUTER_ADDRESS=$($networks.work.address)"
    "WORK_PREFIX=$prefixLength"
    "WORK_SERVICES_ADDRESS=$servicesAddress"
    "WORK_HOST_ADDRESS=$hostAddress"
    "ROUTER_DEFAULT_INTERFACE=$defaultInterface"
    "ROUTER_DEFAULT_GATEWAY=$($networks[$defaultInterface].gateway)"
    "ROUTER_FORWARD_RULES=$forwardRuleValue"
    "ROUTER_MASQUERADE_INTERFACES=$masqueradeValue"
    "ROUTER_PORT_FORWARDS=$($portForwards -join ',')"
) -join "`n"
$envContent += "`n"
$serviceContent = (Get-Content -LiteralPath $serviceSource -Raw).Replace('__INSTALL_ROOT__', $installRoot)
$networkdContent = @"
[Match]
Name=hr-work-host

[Network]
Address=$hostAddress/$prefixLength
DHCP=no
LinkLocalAddressing=no
DNS=$dnsServer
Domains=$domain

[Route]
Destination=0.0.0.0/0
Gateway=$($networks.work.address)
"@ + "`n"
$emergencyNetworkdDestination = '/etc/systemd/network/00-homerouter-emergency.network'
$emergencyNetworkdContent = @"
[Match]
MACAddress=$($networks.emergency.macAddress)

[Link]
Unmanaged=yes
"@ + "`n"
$workParentNetworkdDestination = '/etc/systemd/network/00-homerouter-work-parent.network'
$workParentNetworkdContent = @"
[Match]
MACAddress=$($networks.work.macAddress)

[Link]
Unmanaged=yes
"@ + "`n"
$maskNumber = [long]([Math]::Pow(2, 32) - [Math]::Pow(2, 32 - $prefixLength))
$mask = '{0}.{1}.{2}.{3}' -f (($maskNumber -shr 24) -band 255), (($maskNumber -shr 16) -band 255), (($maskNumber -shr 8) -band 255), ($maskNumber -band 255)
$subnetAddress = $networks.work.subnet.Split('/')[0]
$dhcpLines = @(
    "option domain-name `"$domain`";"
    "option domain-name-servers $dnsServer;"
    'default-lease-time 600;'
    'max-lease-time 7200;'
    'ddns-update-style none;'
    'authoritative;'
    "subnet $subnetAddress netmask $mask {"
    "  option routers $($networks.work.address);"
    "  range dynamic-bootp $rangeStart $rangeEnd;"
    '}'
)
foreach ($reservation in $reservations) {
    $dhcpLines += "host $($reservation.name) { hardware ethernet $($reservation.macAddress); fixed-address $($reservation.address); }"
}
$dhcpContent = ($dhcpLines -join "`n") + "`n"

$generatedFiles = [ordered]@{
    $envFile = $envContent
    $serviceDestination = $serviceContent
    $networkdDestination = $networkdContent
    $emergencyNetworkdDestination = $emergencyNetworkdContent
    $workParentNetworkdDestination = $workParentNetworkdContent
    $dhcpDestination = $dhcpContent
}
$restartRequired = $false
foreach ($path in $generatedFiles.Keys) {
    if (-not (Test-Path -LiteralPath $path -PathType Leaf) -or
        (Get-Content -LiteralPath $path -Raw) -cne $generatedFiles[$path]) {
        $restartRequired = $true
    }
}
foreach ($sourceFile in Get-ChildItem -LiteralPath $sourceRouter -File -Recurse) {
    $relativePath = [System.IO.Path]::GetRelativePath($sourceRouter, $sourceFile.FullName)
    $destination = Join-Path $installRouter $relativePath
    if (-not (Test-Path -LiteralPath $destination -PathType Leaf) -or
        (Get-FileHash -LiteralPath $sourceFile.FullName -Algorithm SHA256).Hash -ne
        (Get-FileHash -LiteralPath $destination -Algorithm SHA256).Hash) {
        $restartRequired = $true
    }
}
$buildEnvFile = [System.IO.Path]::GetTempFileName()
try {
    [System.IO.File]::WriteAllText($buildEnvFile, $envContent, [System.Text.UTF8Encoding]::new($false))
    & podman compose --env-file $buildEnvFile --file (Join-Path $sourceRouter 'compose.yaml') build
}
finally {
    Remove-Item -LiteralPath $buildEnvFile -Force
}
$serviceState = (& systemctl show --property=ActiveState --value homerouter-compose.service).Trim()
if ($serviceState -eq 'active' -and $restartRequired) {
    & systemctl stop homerouter-compose.service
}
$legacyNetworkd = '/etc/systemd/network/10-homerouter-lan-host.network'
if ((Test-Path -LiteralPath $legacyNetworkd -PathType Leaf) -and
    (Test-Path -LiteralPath $envFile -PathType Leaf)) {
    $previousSettings = @{}
    foreach ($line in Get-Content -LiteralPath $envFile) {
        if ($line -match '^([A-Z_]+)=(.*)$') {
            $previousSettings[$Matches[1]] = $Matches[2]
        }
    }
    if ($previousSettings.LAN_HOST_ADDRESS -and $previousSettings.LAN_PREFIX) {
        $legacyContent = @"
[Match]
Name=hr-lan-host

[Network]
Address=$($previousSettings.LAN_HOST_ADDRESS)/$($previousSettings.LAN_PREFIX)
DHCP=no
LinkLocalAddressing=no
"@ + "`n"
        if ((Get-Content -LiteralPath $legacyNetworkd -Raw) -ceq $legacyContent) {
            Remove-Item -LiteralPath $legacyNetworkd
        }
        else {
            Write-Warning "Preserving modified legacy networkd file '$legacyNetworkd'."
        }
    }
}
New-Item -ItemType Directory -Path $installRouter, (Join-Path $installRouter 'leases') -Force | Out-Null
foreach ($sourceFile in Get-ChildItem -LiteralPath $sourceRouter -File -Recurse) {
    $relativePath = [System.IO.Path]::GetRelativePath($sourceRouter, $sourceFile.FullName)
    Copy-FileIfChanged -Source $sourceFile.FullName -Destination (Join-Path $installRouter $relativePath) | Out-Null
}
foreach ($path in $generatedFiles.Keys) {
    if (-not (Test-Path -LiteralPath $path -PathType Leaf) -or
        (Get-Content -LiteralPath $path -Raw) -cne $generatedFiles[$path]) {
        [System.IO.File]::WriteAllText($path, $generatedFiles[$path], [System.Text.UTF8Encoding]::new($false))
    }
}

$testScriptSource = Join-Path $projectRoot 'test-internet.ps1'
$testScriptDestination = Join-Path $installRoot 'test-internet.ps1'
Copy-FileIfChanged -Source $testScriptSource -Destination $testScriptDestination | Out-Null

& systemctl daemon-reload
& systemctl enable homerouter-compose.service
& systemctl start homerouter-compose.service

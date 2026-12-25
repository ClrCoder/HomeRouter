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

$networkNames = @('emergency', 'corp')
Assert-AllowedKeys $configuredInterfaces $networkNames 'interfaces'
Assert-AllowedKeys $routing @('defaultInterface', 'forward', 'masquerade') 'routing'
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
        @('macAddress', 'subnet', 'address', 'testClientAddress')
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

if ($networks.emergency.macAddress -eq $networks.corp.macAddress) {
    throw 'Emergency and corp must use different MAC addresses.'
}
if ($networks.emergency.address -eq $networks.corp.address) {
    throw 'Emergency and corp must use different router addresses.'
}
if (Test-IPv4SubnetsOverlap $networks.emergency.subnet $networks.corp.subnet) {
    throw 'Emergency and corp subnets must not overlap.'
}
if ([string]::IsNullOrWhiteSpace($networks.emergency.gateway)) {
    throw "Configuration value 'interfaces.emergency.gateway' is required."
}

$testClientAddress = [string](Get-RequiredValue $configuredInterfaces.corp 'testClientAddress' 'interfaces.corp.testClientAddress')
Assert-IPv4Address -Address $testClientAddress -Name 'interfaces.corp.testClientAddress'
if (-not (Test-IPv4AddressInSubnet $testClientAddress $networks.corp.subnet) -or
    $testClientAddress -eq $networks.corp.address) {
    throw "Corp test client address '$testClientAddress' must be distinct and belong to subnet '$($networks.corp.subnet)'."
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
if ($missingPackages.Count -gt 0) {
    & apt-get update
    & apt-get install --yes $missingPackages
}

& podman compose version | Out-Null
$links = (& ip -j link show) | ConvertFrom-Json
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
if ($parentInterfaces.emergency -eq $parentInterfaces.corp) {
    throw 'Emergency and corp MAC addresses must identify different interfaces.'
}

$projectRoot = $PSScriptRoot
$sourceRouter = Join-Path $projectRoot 'router'
$installRoot = '/opt/homerouter'
$installRouter = Join-Path $installRoot 'router'
$envFile = Join-Path $installRouter '.env'
$serviceSource = Join-Path $sourceRouter 'homerouter-compose.service'
$serviceDestination = '/etc/systemd/system/homerouter-compose.service'
$composeFile = Join-Path $installRouter 'compose.yaml'
$restartRequired = -not (Test-Path -LiteralPath $serviceDestination -PathType Leaf)

New-Item -ItemType Directory -Path $installRouter -Force | Out-Null
foreach ($sourceFile in Get-ChildItem -LiteralPath $sourceRouter -File -Recurse) {
    $relativePath = [System.IO.Path]::GetRelativePath($sourceRouter, $sourceFile.FullName)
    $destination = Join-Path $installRouter $relativePath
    if (Copy-FileIfChanged -Source $sourceFile.FullName -Destination $destination) {
        $restartRequired = $true
    }
}

$forwardRuleValue = $forwardRules -join ','
$masqueradeValue = $masqueradeInterfaces -join ','
$envContent = @(
    "EMERGENCY_PARENT=$($parentInterfaces.emergency)"
    "EMERGENCY_SUBNET=$($networks.emergency.subnet)"
    "EMERGENCY_GATEWAY=$($networks.emergency.gateway)"
    "EMERGENCY_ROUTER_ADDRESS=$($networks.emergency.address)"
    "CORP_PARENT=$($parentInterfaces.corp)"
    "CORP_SUBNET=$($networks.corp.subnet)"
    "CORP_ROUTER_ADDRESS=$($networks.corp.address)"
    "CORP_TEST_ADDRESS=$testClientAddress"
    "ROUTER_DEFAULT_INTERFACE=$defaultInterface"
    "ROUTER_DEFAULT_GATEWAY=$($networks[$defaultInterface].gateway)"
    "ROUTER_FORWARD_RULES=$forwardRuleValue"
    "ROUTER_MASQUERADE_INTERFACES=$masqueradeValue"
) -join "`n"
$envContent += "`n"
if (-not (Test-Path -LiteralPath $envFile -PathType Leaf) -or
    (Get-Content -LiteralPath $envFile -Raw) -cne $envContent) {
    [System.IO.File]::WriteAllText($envFile, $envContent, [System.Text.UTF8Encoding]::new($false))
    $restartRequired = $true
}

$serviceContent = (Get-Content -LiteralPath $serviceSource -Raw).Replace('__INSTALL_ROOT__', $installRoot)
if (-not (Test-Path -LiteralPath $serviceDestination -PathType Leaf) -or
    (Get-Content -LiteralPath $serviceDestination -Raw) -cne $serviceContent) {
    [System.IO.File]::WriteAllText(
        $serviceDestination,
        $serviceContent,
        [System.Text.UTF8Encoding]::new($false)
    )
    $restartRequired = $true
}

$testScriptSource = Join-Path $projectRoot 'test-internet.ps1'
$testScriptDestination = Join-Path $installRoot 'test-internet.ps1'
Copy-FileIfChanged -Source $testScriptSource -Destination $testScriptDestination | Out-Null

& podman compose --env-file $envFile --file $composeFile build
& systemctl daemon-reload
& systemctl enable homerouter-compose.service
$serviceState = (& systemctl show --property=ActiveState --value homerouter-compose.service).Trim()
if ($serviceState -eq 'active' -and $restartRequired) {
    & systemctl restart homerouter-compose.service
}
else {
    & systemctl start homerouter-compose.service
}

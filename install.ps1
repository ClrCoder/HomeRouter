[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)]
    [ValidatePattern('^(?:[0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}$')]
    [string]$EmergencyMacAddress,

    [Parameter(Mandatory)]
    [ValidatePattern('^(?:[0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}$')]
    [string]$CorpMacAddress,

    [string]$EmergencySubnet = '10.0.2.0/24',
    [string]$EmergencyGateway = '10.0.2.2',
    [string]$EmergencyRouterAddress = '10.0.2.100',
    [string]$CorpSubnet = '192.168.56.0/24',
    [string]$CorpRouterAddress = '192.168.56.1',
    [string]$CorpTestAddress = '192.168.56.2',

    [switch]$ForceConfiguration
)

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

if (-not $IsLinux) {
    throw 'HomeRouter installation requires Linux.'
}

if ([Environment]::UserName -ne 'root') {
    throw 'Run this installer as root.'
}

Assert-IPv4Subnet -Subnet $EmergencySubnet -Name 'EmergencySubnet'
Assert-IPv4Subnet -Subnet $CorpSubnet -Name 'CorpSubnet'
Assert-IPv4Address -Address $EmergencyGateway -Name 'EmergencyGateway'
Assert-IPv4Address -Address $EmergencyRouterAddress -Name 'EmergencyRouterAddress'
Assert-IPv4Address -Address $CorpRouterAddress -Name 'CorpRouterAddress'
Assert-IPv4Address -Address $CorpTestAddress -Name 'CorpTestAddress'
if (-not (Test-IPv4AddressInSubnet $EmergencyGateway $EmergencySubnet) -or
    -not (Test-IPv4AddressInSubnet $EmergencyRouterAddress $EmergencySubnet)) {
    throw 'Emergency gateway and router address must belong to EmergencySubnet.'
}
if (-not (Test-IPv4AddressInSubnet $CorpRouterAddress $CorpSubnet) -or
    -not (Test-IPv4AddressInSubnet $CorpTestAddress $CorpSubnet)) {
    throw 'Corp router and test addresses must belong to CorpSubnet.'
}
if ($CorpRouterAddress -eq $CorpTestAddress) {
    throw 'CorpRouterAddress and CorpTestAddress must be different.'
}
if ($EmergencyGateway -eq $EmergencyRouterAddress) {
    throw 'EmergencyGateway and EmergencyRouterAddress must be different.'
}
if (Test-IPv4SubnetsOverlap $EmergencySubnet $CorpSubnet) {
    throw 'EmergencySubnet and CorpSubnet must not overlap.'
}

foreach ($commandName in @('systemctl', 'apt-get')) {
    if (-not (Get-Command $commandName -ErrorAction SilentlyContinue)) {
        throw "Required command '$commandName' is not installed."
    }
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
    if (-not $PSCmdlet.ShouldProcess(($missingPackages -join ', '), 'Install prerequisites')) {
        return
    }
    & apt-get update
    & apt-get install --yes $missingPackages
}

& podman compose version | Out-Null
$links = (& ip -j link show) | ConvertFrom-Json
$emergencyMatches = @($links | Where-Object { $_.address -eq $EmergencyMacAddress })
$corpMatches = @($links | Where-Object { $_.address -eq $CorpMacAddress })
if ($emergencyMatches.Count -ne 1) {
    throw "Expected one interface with Emergency MAC $EmergencyMacAddress; found $($emergencyMatches.Count)."
}
if ($corpMatches.Count -ne 1) {
    throw "Expected one interface with corp MAC $CorpMacAddress; found $($corpMatches.Count)."
}

$emergencyParent = $emergencyMatches[0].ifname
$corpParent = $corpMatches[0].ifname
if ($emergencyParent -eq $corpParent) {
    throw 'Emergency and corp MAC addresses must identify different interfaces.'
}
& ip link show dev $emergencyParent | Out-Null
& ip link show dev $corpParent | Out-Null

$projectRoot = $PSScriptRoot
$sourceRouter = Join-Path $projectRoot 'router'
$installRoot = '/opt/homerouter'
$installRouter = Join-Path $installRoot 'router'
$envFile = Join-Path $installRouter '.env'
$serviceSource = Join-Path $sourceRouter 'homerouter-compose.service'
$serviceDestination = '/etc/systemd/system/homerouter-compose.service'
$composeFile = Join-Path $installRouter 'compose.yaml'

if ($PSCmdlet.ShouldProcess($installRoot, 'Install HomeRouter container project')) {
    New-Item -ItemType Directory -Path $installRouter -Force | Out-Null
    Copy-Item -Path (Join-Path $sourceRouter '*') -Destination $installRouter -Recurse -Force

    if ($ForceConfiguration -or -not (Test-Path $envFile)) {
        @(
            "EMERGENCY_PARENT=$emergencyParent"
            "EMERGENCY_SUBNET=$EmergencySubnet"
            "EMERGENCY_GATEWAY=$EmergencyGateway"
            "EMERGENCY_ROUTER_ADDRESS=$EmergencyRouterAddress"
            "CORP_PARENT=$corpParent"
            "CORP_SUBNET=$CorpSubnet"
            "CORP_ROUTER_ADDRESS=$CorpRouterAddress"
            "CORP_TEST_ADDRESS=$CorpTestAddress"
        ) | Set-Content -Path $envFile
    }

    (Get-Content -Raw $serviceSource).Replace('__INSTALL_ROOT__', $installRoot) |
        Set-Content -Path $serviceDestination

    Copy-Item -Path (Join-Path $projectRoot 'test-internet.ps1') -Destination $installRoot -Force
    & podman compose --env-file $envFile --file $composeFile build
    & systemctl daemon-reload
    & systemctl enable --now homerouter-compose.service
}

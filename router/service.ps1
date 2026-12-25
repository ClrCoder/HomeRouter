[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [ValidateSet('start', 'stop')]
    [string]$Operation
)

$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
Set-Location $PSScriptRoot

$settings = @{}
foreach ($line in Get-Content -LiteralPath '.env') {
    if ($line -match '^([A-Z_]+)=(.*)$') {
        $settings[$Matches[1]] = $Matches[2]
    }
}
foreach ($name in @('EMERGENCY_PARENT', 'EMERGENCY_PREFIX', 'EMERGENCY_ROUTER_ADDRESS',
        'WORK_PARENT', 'WORK_PREFIX', 'WORK_ROUTER_ADDRESS', 'WORK_SERVICES_ADDRESS', 'WORK_HOST_ADDRESS')) {
    if ([string]::IsNullOrWhiteSpace($settings[$name])) {
        throw "Missing $name in generated environment."
    }
}

function Test-Native {
    param([scriptblock]$Command)
    $PSNativeCommandUseErrorActionPreference = $false
    & $Command 2>$null | Out-Null
    return $LASTEXITCODE -eq 0
}

function Wait-Until {
    param([scriptblock]$Condition, [string]$Description)
    for ($attempt = 0; $attempt -lt 60; $attempt++) {
        if (& $Condition) {
            return
        }
        Start-Sleep -Seconds 1
    }
    throw "Timed out waiting for $Description."
}

function Stop-Router {
    $running = & podman ps --filter name='^homerouter-core$' --format '{{.Names}}'
    if ($running -contains 'homerouter-core') {
        $pidValue = [int](& podman inspect --format '{{.State.Pid}}' homerouter-core)
        if (Test-Native { ip link show dev hr-work-host }) {
            & ip link delete hr-work-host
        }
        if (Test-Native { nsenter -t $pidValue -n -- ip link show dev hr-work-core }) {
            & nsenter -t $pidValue -n -- ip link delete hr-work-core
        }
        foreach ($parent in @($settings.WORK_PARENT, $settings.EMERGENCY_PARENT)) {
            if (Test-Native { nsenter -t $pidValue -n -- ip link show dev $parent }) {
                & nsenter -t $pidValue -n -- ip link set dev $parent down
                & nsenter -t $pidValue -n -- ip address flush dev $parent
                & nsenter -t $pidValue -n -- ip link set dev $parent netns 1
            }
        }
    }
    & podman compose --env-file .env --file compose.yaml down
}

if ($Operation -eq 'stop') {
    Stop-Router
    return
}

if (Test-Native { ip link show dev hr-work-host }) {
    throw "Interface 'hr-work-host' already exists; refusing to replace it."
}
try {
    & networkctl reload
    & podman compose --env-file .env --file compose.yaml up --detach
    $corePid = [int](& podman inspect --format '{{.State.Pid}}' homerouter-core)
    $servicesPid = [int](& podman inspect --format '{{.State.Pid}}' homerouter-work-services)
    if ($corePid -le 0 -or $servicesPid -le 0) {
        throw 'Core and work services containers must both be running.'
    }

    & ip link set dev $settings.EMERGENCY_PARENT netns $corePid
    & nsenter -t $corePid -n -- ip address flush dev $settings.EMERGENCY_PARENT
    & nsenter -t $corePid -n -- ip addr add "$($settings.EMERGENCY_ROUTER_ADDRESS)/$($settings.EMERGENCY_PREFIX)" dev $settings.EMERGENCY_PARENT
    & nsenter -t $corePid -n -- ip link set dev $settings.EMERGENCY_PARENT up
    & ip link set dev $settings.WORK_PARENT netns $corePid
    & nsenter -t $corePid -n -- ip link set dev $settings.WORK_PARENT up
    & nsenter -t $corePid -n -- ip link add link $settings.WORK_PARENT name hr-work-core type macvlan mode bridge
    & nsenter -t $corePid -n -- ip addr add "$($settings.WORK_ROUTER_ADDRESS)/$($settings.WORK_PREFIX)" dev hr-work-core
    & nsenter -t $corePid -n -- ip link set dev hr-work-core up
    & nsenter -t $corePid -n -- ip link add link $settings.WORK_PARENT name hr-work-svc type macvlan mode bridge
    & nsenter -t $corePid -n -- ip link set dev hr-work-svc netns $servicesPid
    & nsenter -t $servicesPid -n -- ip link set dev hr-work-svc name work
    & nsenter -t $servicesPid -n -- ip addr add "$($settings.WORK_SERVICES_ADDRESS)/$($settings.WORK_PREFIX)" dev work
    & nsenter -t $servicesPid -n -- ip link set dev work up
    & nsenter -t $corePid -n -- ip link add link $settings.WORK_PARENT name hr-work-host type macvlan mode bridge
    & nsenter -t $corePid -n -- ip link set dev hr-work-host netns 1
    & networkctl reload
    Wait-Until {
        $PSNativeCommandUseErrorActionPreference = $false
        & networkctl reconfigure hr-work-host 2>$null | Out-Null
        $addresses = (& ip -j address show dev hr-work-host 2>$null | ConvertFrom-Json)
        return @($addresses.addr_info | Where-Object { $_.local -eq $settings.WORK_HOST_ADDRESS }).Count -gt 0
    } 'the networkd-managed host work address'
    Wait-Until { Test-Native { podman exec homerouter-core nft list table ip homerouter } } 'core routing setup'
    Wait-Until { Test-Native { podman exec homerouter-work-services systemctl is-active --quiet work-dhcp.service } } 'the work DHCP service'
}
catch {
    $failure = $_
    try {
        Stop-Router
    }
    catch {
        Write-Warning "Cleanup failed: $($_.Exception.Message)"
    }
    throw $failure
}

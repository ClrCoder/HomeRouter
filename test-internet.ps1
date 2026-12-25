[CmdletBinding()]
param(
    [ValidatePattern('^[A-Za-z0-9][A-Za-z0-9.-]*$')]
    [ValidateNotNullOrEmpty()]
    [string]$Target = '1.1.1.1'
)

$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true

if ([Environment]::UserName -ne 'root') {
    throw 'Run this test as root.'
}

$targetAddress = $null
if (-not [System.Net.IPAddress]::TryParse($Target, [ref]$targetAddress)) {
    $targetAddress = [System.Net.Dns]::GetHostAddresses($Target) |
        Where-Object AddressFamily -eq ([System.Net.Sockets.AddressFamily]::InterNetwork) |
        Select-Object -First 1
}
if ($null -eq $targetAddress -or
    $targetAddress.AddressFamily -ne [System.Net.Sockets.AddressFamily]::InterNetwork) {
    throw "Target '$Target' must resolve to an IPv4 address."
}

$settings = @{}
foreach ($line in Get-Content -LiteralPath (Join-Path $PSScriptRoot 'router/.env')) {
    if ($line -match '^([A-Z_]+)=(.*)$') {
        $settings[$Matches[1]] = $Matches[2]
    }
}
$clientName = 'homerouter-work-test'
$corePid = [int](& podman inspect --format '{{.State.Pid}}' homerouter-core)
if ($corePid -le 0) {
    throw 'The core container is not running.'
}
$existing = & podman ps --all --filter "name=^$clientName$" --format '{{.Names}}'
if ($existing -contains $clientName) {
    throw "Container '$clientName' already exists."
}

$route = @((& ip -j -4 route get $targetAddress.ToString()) | ConvertFrom-Json)
if ($route.Count -ne 1 -or $route[0].dev -ne 'hr-work-host' -or
    $route[0].gateway -ne $settings.WORK_ROUTER_ADDRESS) {
    throw "The host route to $targetAddress does not go through the core's work interface."
}
Write-Output "Testing host connectivity through $($route[0].gateway) on $($route[0].dev)."
& ping -c 3 -W 3 $targetAddress.ToString()

$created = $false
try {
    $dhcpScript = Join-Path $PSScriptRoot 'router/spokes/work/udhcpc-test.sh'
    & podman run --detach --name $clientName --network none --cap-add NET_ADMIN --cap-add NET_RAW `
        --env "WORK_PREFIX=$($settings.WORK_PREFIX)" --env "WORK_ROUTER_ADDRESS=$($settings.WORK_ROUTER_ADDRESS)" `
        --volume "${dhcpScript}:/udhcpc-test.sh:ro" docker.io/library/busybox:1.36.1 sleep 3600 | Out-Null
    $created = $true
    $clientPid = [int](& podman inspect --format '{{.State.Pid}}' $clientName)
    & nsenter -t $corePid -n -- ip link add link $settings.WORK_PARENT name hr-work-test type macvlan mode bridge
    & nsenter -t $corePid -n -- ip link set dev hr-work-test netns $clientPid
    & nsenter -t $clientPid -n -- ip link set dev hr-work-test name work
    & podman exec $clientName ip link set work up
    & podman exec $clientName udhcpc -f -q -t 5 -T 3 -i work -s /udhcpc-test.sh
    & podman exec $clientName ip address show dev work
    & podman exec $clientName ip route show
    & podman exec $clientName ping -c 1 -W 3 $settings.WORK_ROUTER_ADDRESS
    & podman exec $clientName ping -c 3 -W 3 $targetAddress.ToString()
}
finally {
    if ($created) {
        & podman rm --force --time 0 $clientName | Out-Null
    }
    $PSNativeCommandUseErrorActionPreference = $false
    & nsenter -t $corePid -n -- ip link show dev hr-work-test 2>$null | Out-Null
    if ($LASTEXITCODE -eq 0) {
        & nsenter -t $corePid -n -- ip link delete hr-work-test
        if ($LASTEXITCODE -ne 0) {
            Write-Warning 'Could not remove the temporary work test interface.'
        }
    }
}

[CmdletBinding()]
param(
    [ValidatePattern('^[A-Za-z0-9][A-Za-z0-9.-]*$')]
    [ValidateNotNullOrEmpty()]
    [string]$RouterAddress = '192.168.56.1',

    [ValidatePattern('^[A-Za-z0-9][A-Za-z0-9.-]*$')]
    [ValidateNotNullOrEmpty()]
    [string]$Target = '1.1.1.1'
)

$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true

if (-not (Get-Command podman -ErrorAction SilentlyContinue)) {
    throw 'Podman is not installed.'
}

if ([Environment]::UserName -ne 'root') {
    throw 'Run this test as root so it uses the router Compose project.'
}

$routerRunning = (& podman inspect --format '{{.State.Running}}' homerouter-core).Trim()
if ($routerRunning -ne 'true') {
    throw 'The homerouter-core container is not running.'
}

$composeFile = Join-Path $PSScriptRoot 'router/compose.yaml'
$projectDirectory = Join-Path $PSScriptRoot 'router'
$envFile = Join-Path $projectDirectory '.env'
$clientName = 'homerouter-corp-test'

& podman compose --env-file $envFile --file $composeFile --profile test up --detach corp-test
try {
    & podman exec $clientName ping -c 1 -W 3 $RouterAddress
    & podman exec $clientName ping -c 3 -W 3 $Target
}
finally {
    & podman compose --env-file $envFile --file $composeFile --profile test stop corp-test
}

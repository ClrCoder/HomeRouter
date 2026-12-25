$ErrorActionPreference = 'Stop'
$coreScript = Join-Path $PSScriptRoot '../router/core/core.ps1'

$env:EMERGENCY_ROUTER_ADDRESS = '10.0.2.100'
$env:WORK_ROUTER_ADDRESS = '192.168.56.1'
$env:ROUTER_DEFAULT_INTERFACE = 'emergency'
$env:ROUTER_DEFAULT_GATEWAY = '10.0.2.2'
$env:ROUTER_FORWARD_RULES = 'work:emergency'
$env:ROUTER_MASQUERADE_INTERFACES = 'emergency'
$env:ROUTER_PORT_FORWARDS = 'emergency:work:tcp:22:192.168.56.2:22:10.0.2.2/32'

function global:ip {
    if ($args[0] -eq '-j') {
        return '[{"ifname":"wan0","addr_info":[{"family":"inet","local":"10.0.2.100"}]},{"ifname":"work0","addr_info":[{"family":"inet","local":"192.168.56.1"}]}]'
    }
}

function global:readlink { return 'net:[test]' }
function global:Start-Sleep { throw 'test-stop' }

function global:nft {
    if ($args[0] -eq 'list' -and $args[1] -eq 'tables') {
        return $global:existingTables
    }
    if ($args[0] -eq '--check') {
        $global:checkedRules = Get-Content -LiteralPath $args[2] -Raw
        if ($global:rejectRules) {
            throw 'test-rejected-rules'
        }
    }
    elseif ($args[0] -eq '--file') {
        $global:appliedRules = Get-Content -LiteralPath $args[1] -Raw
        $global:applyCount++
    }
}

function Invoke-Core {
    $global:checkedRules = $null
    $global:appliedRules = $null
    $global:applyCount = 0
    try {
        & $coreScript | Out-Null
        throw 'Core unexpectedly returned.'
    }
    catch {
        return $_.Exception.Message
    }
}

function Assert-Contains {
    param([string]$Text, [string]$Expected)
    if (-not $Text.Contains($Expected)) {
        throw "Expected rules to contain: $Expected"
    }
}

$global:existingTables = @('table ip homerouter', 'table ip homerouter_nat')
$global:rejectRules = $false
if ((Invoke-Core) -ne 'test-stop') {
    throw 'Core did not complete its ruleset application.'
}
if ($global:applyCount -ne 1 -or $global:checkedRules -cne $global:appliedRules) {
    throw 'The core must validate and apply the same ruleset once.'
}
Assert-Contains $global:appliedRules 'delete table ip homerouter'
Assert-Contains $global:appliedRules 'delete table ip homerouter_nat'
Assert-Contains $global:appliedRules 'iifname "wan0" ip saddr 10.0.2.2/32 tcp dport 22 dnat to 192.168.56.2:22'
Assert-Contains $global:appliedRules 'iifname "wan0" oifname "work0" ip saddr 10.0.2.2/32 ip daddr 192.168.56.2 tcp dport 22 ct status dnat accept'
Assert-Contains $global:appliedRules 'oifname "wan0" masquerade'

$global:existingTables = @()
$env:ROUTER_PORT_FORWARDS = ''
if ((Invoke-Core) -ne 'test-stop' -or $global:applyCount -ne 1 -or
    $global:appliedRules.Contains(' dnat to ')) {
    throw 'The core must apply a working ruleset without port forwards.'
}
Assert-Contains $global:appliedRules 'iifname "work0" oifname "wan0" accept'

$env:ROUTER_PORT_FORWARDS = 'emergency:work:udp:53:192.168.56.3:5353:0.0.0.0/0'
if ((Invoke-Core) -ne 'test-stop') {
    throw 'The core did not accept a UDP port forward.'
}
Assert-Contains $global:appliedRules 'ip saddr 0.0.0.0/0 udp dport 53 dnat to 192.168.56.3:5353'
Assert-Contains $global:appliedRules 'ip daddr 192.168.56.3 udp dport 5353 ct status dnat accept'

$env:ROUTER_PORT_FORWARDS = 'emergency:work:tcp:22:192.168.56.2:22:10.0.2.2/32'
$global:rejectRules = $true
if ((Invoke-Core) -ne 'test-rejected-rules' -or $global:applyCount -ne 0) {
    throw 'Rejected nftables rules must not be applied.'
}

$global:rejectRules = $false
$env:ROUTER_PORT_FORWARDS = 'emergency:work:tcp:22:192.168.56.2:22:not-a-subnet'
if ((Invoke-Core) -notlike 'Invalid addresses in port forward*' -or $global:applyCount -ne 0) {
    throw 'Invalid port-forward addresses must be rejected before applying rules.'
}

Write-Output 'Core rules tests passed.'

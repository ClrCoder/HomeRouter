#!/usr/bin/env pwsh
#Requires -Version 7.7
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

[CmdletBinding()]
param()

. (Join-Path $PSScriptRoot '../lib/common/common.ps1')

$configuration = New-PesterConfiguration
$configuration.Run.Path = $PSScriptRoot
$configuration.Run.PassThru = $true
$configuration.Output.Verbosity = 'Detailed'

$result = Invoke-Pester -Configuration $configuration
if ($result.Result -ne 'Passed') {
    throw "Unit tests did not pass: $($result.FailedCount) failed."
}

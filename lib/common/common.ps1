#Requires -Version 7.7

# Shared scripting baseline. Dot-source it from callable scripts, resolving
# the path from $PSScriptRoot:
#   . (Join-Path $PSScriptRoot 'lib/common/common.ps1')
# Loading it more than once is harmless.

# Catch uninitialized variables and missing properties. Pin the version so a
# PowerShell upgrade does not silently change the rules.
Set-StrictMode -Version 7.7

# Make PowerShell errors and nonzero native exit codes stop the script.
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true

# Every external process call goes through this function so unit tests can
# mock it with Pester: Mock Invoke-Process -ParameterFilter { $FilePath -eq 'ip' }
function Invoke-Process {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory, Position = 0)]
        [string]$FilePath,

        [Parameter(Position = 1)]
        [string[]]$ArgumentList = @()
    )

    & $FilePath @ArgumentList
}

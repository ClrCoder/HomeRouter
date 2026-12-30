#Requires -Version 7.7

. (Join-Path $PSScriptRoot '../common/common.ps1')

# Makes Path the root of its own git repository. A missing or empty folder
# becomes a new repository; an existing repository root is reused. Refuses a
# non-empty folder that is not a repository rather than deleting its files.
function Initialize-RenderRepository {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Path
    )

    New-Item -ItemType Directory -Path $Path -Force | Out-Null

    if (Test-Path -LiteralPath (Join-Path $Path '.git')) {
        # Empty output means Path is the repository's top level, not a folder
        # inside some other repository.
        $relativeToRoot = Invoke-Process 'git' @('-C', $Path, 'rev-parse', '--show-cdup')
        if ([string]::IsNullOrEmpty($relativeToRoot)) {
            return
        }
    }

    if (Get-ChildItem -LiteralPath $Path -Force | Select-Object -First 1) {
        throw "Render output '$Path' is not empty and is not a git repository root."
    }

    Invoke-Process 'git' @('init', '--quiet', '--initial-branch=main', $Path)

    # Rendered files are deployed to Linux, so keep LF line endings even when
    # the repository is checked out on Windows.
    $attributes = @(
        '* text=auto eol=lf'
    )
    Set-Content -LiteralPath (Join-Path $Path '.gitattributes') -Value $attributes
}

function Render-Topology {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$TopologyPath,

        [string]$OutputPath
    )

    $topologyFile = Get-Item -LiteralPath $TopologyPath
    if (-not $OutputPath) {
        $OutputPath = Join-Path $topologyFile.DirectoryName 'out' $topologyFile.BaseName
    }
    $OutputPath = [System.IO.Path]::GetFullPath($OutputPath)

    Initialize-RenderRepository -Path $OutputPath

    # host/ mirrors the real host's filesystem: host/etc/x is meant for /etc/x.
    New-Item -ItemType Directory -Path (Join-Path $OutputPath 'host') -Force | Out-Null

    $OutputPath
}

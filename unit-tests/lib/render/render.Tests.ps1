BeforeAll {
    . (Join-Path $PSScriptRoot '../../../lib/render/render.ps1')

    function New-Topology([string]$Directory) {
        New-Item -ItemType Directory -Path $Directory -Force | Out-Null
        $path = Join-Path $Directory 'lab-vm.ps1'
        Set-Content -LiteralPath $path -Value '# topology'
        $path
    }
}

Describe 'Render-Topology' {
    It 'renders into its own git repository next to the topology, even inside another repository' {
        $fork = Join-Path $TestDrive 'fork'
        $topology = New-Topology (Join-Path $fork 'configs')
        Invoke-Process 'git' @('init', '--quiet', $fork)

        Push-Location $TestDrive
        try {
            $output = Render-Topology -TopologyPath $topology
        }
        finally {
            Pop-Location
        }

        $output | Should -Be (Join-Path $fork 'configs/out/lab-vm')
        Join-Path $output '.git' | Should -Exist
        Join-Path $output 'host' | Should -Exist
        Invoke-Process 'git' @('-C', $output, 'rev-parse', '--show-cdup') | Should -BeNullOrEmpty
    }

    It 'initializes the repository to keep LF line endings on every platform' {
        $topology = New-Topology (Join-Path $TestDrive 'attributes')
        $output = Render-Topology -TopologyPath $topology

        $arguments = @(
            '-C', $output
            'check-attr', 'text', 'eol', '--'
            'host/etc/example.conf'
        )
        Invoke-Process 'git' $arguments | Should -Be @(
            'host/etc/example.conf: text: auto'
            'host/etc/example.conf: eol: lf'
        )
    }

    It 'renders an empty topology file to an empty render repository' {
        $directory = Join-Path $TestDrive 'empty'
        New-Item -ItemType Directory -Path $directory | Out-Null
        $topology = New-Item -ItemType File -Path (Join-Path $directory 'empty.ps1')

        $output = Render-Topology -TopologyPath $topology.FullName

        Get-ChildItem -LiteralPath $output -Force -Name | Sort-Object | Should -Be @('.git', '.gitattributes', 'host')
        Get-ChildItem -LiteralPath (Join-Path $output 'host') -Force | Should -BeNullOrEmpty
    }

    It 'reuses an existing render repository without touching its files' {
        $topology = New-Topology (Join-Path $TestDrive 'reuse')
        $output = Render-Topology -TopologyPath $topology
        $marker = Join-Path $output 'host/marker'
        Set-Content -LiteralPath $marker -Value 'kept'

        Render-Topology -TopologyPath $topology | Should -Be $output

        Get-Content -LiteralPath $marker | Should -Be 'kept'
    }

    It 'refuses a non-empty folder that is not a git repository' {
        $topology = New-Topology (Join-Path $TestDrive 'refuse')
        $output = Join-Path $TestDrive 'refuse/out/lab-vm'
        New-Item -ItemType Directory -Path $output -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $output 'user-file') -Value 'mine'

        { Render-Topology -TopologyPath $topology } | Should -Throw '*not empty*'

        Join-Path $output 'user-file' | Should -Exist
        Join-Path $output '.git' | Should -Not -Exist
    }
}

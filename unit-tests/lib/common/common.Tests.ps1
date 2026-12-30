BeforeAll {
    . (Join-Path $PSScriptRoot '../../../lib/common/common.ps1')
}

Describe 'Invoke-Process' {
    It 'passes each argument unchanged and returns the output' {
        Invoke-Process 'printf' @('%s|', 'a b', '-n') | Should -Be 'a b|-n|'
    }

    It 'follows the caller''s native error preference like a direct call' {
        { Invoke-Process 'false' } | Should -Throw

        $PSNativeCommandUseErrorActionPreference = $false
        Invoke-Process 'false'
        $LASTEXITCODE | Should -Be 1
    }

    It 'leaves the process exit code in $LASTEXITCODE' {
        { Invoke-Process 'sh' @('-c', 'exit 7') } | Should -Throw
        $LASTEXITCODE | Should -Be 7

        Invoke-Process 'true'
        $LASTEXITCODE | Should -Be 0
    }
}

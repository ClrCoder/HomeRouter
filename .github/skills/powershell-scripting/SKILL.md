---
name: powershell-scripting
description: "Use when writing, modifying, or reviewing PowerShell scripts. Covers the shared baseline in lib/common/common.ps1, calling external commands through Invoke-Process, Pester unit tests, PowerShell-style APIs over direct .NET calls, callable scripts, thoughtful -WhatIf decisions, and repeat-safe dot-sourced helpers."
---

# PowerShell scripting

## Respect existing scripts

Apply these practices to new scripts. When an existing script follows different conventions, preserve them. Do not retrofit these practices or flag their absence during unrelated edits or reviews. Migrate an existing script only when the task calls for it.

## Choose one script role

- **Callable scripts** are entry points. Put `[CmdletBinding()]` immediately before the script-level `param(...)` block; use `param()` if there are no parameters. Invoke callable scripts rather than dot-sourcing them.
- **Sourced-only scripts** define reusable helpers. Dot-source them to load their definitions; do not make them also act as entry points.

## Keep scripts readable

Put each hashtable or `[pscustomobject]` property on its own line. Do not use
semicolons to compress multiple properties or statements onto one line.
Break up long conditions and group related operations so their intent is easy
to follow without changing their evaluation or error behavior.

```powershell
[pscustomobject]@{
    Organization = $organization
    Project = $project
    Feed = $feed
}
```

## Validate fixed choices

Prefer lowercase values and case-sensitive validation for new fixed-choice parameters, e.g. `[ValidateSet('cli', 'publish', IgnoreCase = $false)]`. This avoids repeated case normalization; preserve existing caller compatibility where needed.

## Prefer PowerShell-style APIs

Use PowerShell's own language features, providers, and cmdlets when they cover the need. For example, use `$env:NAME` rather than `[Environment]::GetEnvironmentVariable('NAME')` or `[Environment]::SetEnvironmentVariable('NAME', $value)`, `Test-Path` rather than `[System.IO.File]::Exists()`, and `Join-Path` rather than `[System.IO.Path]::Combine()`.

Call .NET APIs directly only when PowerShell lacks equivalent functionality or behavior, such as setting a user- or machine-scope environment variable with `[Environment]::SetEnvironmentVariable($name, $value, 'User')`. When the reason is not obvious, add a brief comment explaining why the .NET call is needed.

For well-known user directories, use the cross-platform .NET special folder rather than `$HOME` or a platform-specific environment variable. For example, resolve the user profile with `[Environment]::GetFolderPath([Environment+SpecialFolder]::UserProfile)`. Preserve explicit application-specific path overrides.

## Apply the common scripting baseline

Every new callable script must fail fast. In this repository the baseline lives in `lib/common/common.ps1`. Dot-source it right after the `param(...)` block, before loading other helpers or doing other work, resolving its path from `$PSScriptRoot`:

```powershell
#Requires -Version 7.7

[CmdletBinding()]
param()

. (Join-Path $PSScriptRoot '../lib/common/common.ps1')
```

`common.ps1` applies these settings, so do not repeat them in scripts:

```powershell
# Catch uninitialized variables and missing properties. Pin the version so a
# PowerShell upgrade does not silently change the rules.
Set-StrictMode -Version 7.7

# Make PowerShell errors and nonzero native exit codes stop the script.
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
```

If a native tool uses nonzero exit codes for expected outcomes, handle those explicitly in a narrow scope.

Sourced-only helpers either load the shared baseline themselves or inherit it from the entry point. If a helper inherits it, say so in a comment near the top.

## Never depend on the current location

A callable script must behave the same whatever the caller's current location is. Build every path from `$PSScriptRoot`, and pass full paths to helpers and native commands. Do not use relative paths that resolve against the current location, and do not use `Set-Location` or `cd`.

If a native command only works from a specific directory, use `Push-Location` and restore the caller's location in `finally`. Keep the location change limited to that command; do not make working-directory changes part of a script's normal flow.

Test entry scripts from a different working directory, such as Pester's `$TestDrive`.

## Call external commands through `Invoke-Process`

Call every external command through `Invoke-Process` from `lib/common/common.ps1`, never with `&` or a bare command name. This gives unit tests one place to mock all system interaction.

Pass the command and its arguments as an array, rather than composing a single command-line string:

```powershell
$arguments = @(
    '-j'
    'address', 'show'
    'dev', $device
)
$addresses = Invoke-Process 'ip' $arguments | ConvertFrom-Json
```

`Invoke-Process` is transparent, like `& $command @arguments`: it returns the command's output, follows the caller's error preferences, and leaves the exit code in `$LASTEXITCODE`. With the baseline, a nonzero exit code throws.

In Pester tests, mock it with a parameter filter. A mock replaces the whole call, so set `$global:LASTEXITCODE` in it when the code under test reads the exit code:

```powershell
Mock Invoke-Process { '[]' } -ParameterFilter { $FilePath -eq 'ip' }
Should -Invoke Invoke-Process -Times 1 -ParameterFilter { $ArgumentList -contains 'show' }
```

## Make callable scripts Linux-friendly

A callable script starts with the `pwsh` shebang and is stored executable:

```powershell
#!/usr/bin/env pwsh
```

The shebang must be the first line, before `#Requires`, and the script must have LF line endings when run directly on Linux. Windows checkouts may use CRLF, where the shebang is not used. Set the executable bit so the script can be run directly on Linux. Dot-sourced helpers do not need a shebang or the executable bit.

## Decide carefully whether to support `-WhatIf`

Do not add `-WhatIf` just because a script is callable or has side effects. Add it only when the script performs consequential changes and a preview would help the caller decide whether to proceed. The preview must accurately describe the intended targets and actions, and every side effect—including work delegated to helpers or external commands—must be suppressible when `-WhatIf` is used.

Skip `-WhatIf` for read-only scripts, scripts whose operations cannot be safely or meaningfully previewed, and cases where a preview would add no practical value. Do not expose a success-shaped preview if part of the operation would still make changes. When the operation cannot support a reliable preview, use an appropriate explicit safety check or confirmation instead.

When a useful, complete preview is possible, use `[CmdletBinding(SupportsShouldProcess)]` and guard the relevant changes with `$PSCmdlet.ShouldProcess($target, $action)`.

## Prefer dot-sourced helpers over modules

For scripting code shared within one repository, prefer dot-sourcing a `.ps1` helper over creating a PowerShell module. Resolve helpers relative to the file doing the sourcing, not the current directory.

## Make dot-sourcing safe to repeat

The same `.ps1` helper can be dot-sourced directly by an entry script and indirectly by another helper. In the same scope, loading it again must leave the available functions, existing state, and subsequent behavior unchanged. Apart from an inherited baseline, do not rely on callers to arrange helper load order or deduplicate imports.

- Keep the top level limited to repeat-safe definitions and loading dependencies.
- Do not emit output, change the working directory, or perform work at load time. Apart from applying the shared baseline, do not change the caller's preferences. Put operations in explicitly invoked functions or entry scripts.
- Do not reset caches, overwrite existing state, or append to collections at load time. If a function needs state, initialize it on first use and make any reset explicit.

When checking a helper, compare one load with repeated direct and indirect loads in the same scope. Include a reload after calling the helper so unintended resets of already-initialized state are visible.

## Place PowerShell script tests

Keep unit tests under `unit-tests/`, mirroring the original script's repository-relative directory, and name the test file `{originalScript}.Tests.ps1`, where `{originalScript}` is the original filename without `.ps1`. For example, `lib/common/common.ps1` maps to `unit-tests/lib/common/common.Tests.ps1`.

Unit tests use Pester 6.3 or newer and must not need root or change the system; mock `Invoke-Process` instead. Run them all with `./unit-tests/run.ps1`. Tests that need a real system belong in `e2e-tests/` and run on test VMs.

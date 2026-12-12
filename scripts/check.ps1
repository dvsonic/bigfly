$ErrorActionPreference = 'Stop'
Set-Location (Split-Path $PSScriptRoot -Parent)

stylua --check src
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

selene src
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

& "$PSScriptRoot\build.ps1"
exit $LASTEXITCODE

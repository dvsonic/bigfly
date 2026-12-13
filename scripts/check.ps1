$ErrorActionPreference = 'Stop'
Set-Location (Split-Path $PSScriptRoot -Parent)
. "$PSScriptRoot\_tools.ps1"

stylua --check src
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

selene src
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

& "$PSScriptRoot\build.ps1"
exit $LASTEXITCODE

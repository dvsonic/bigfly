$ErrorActionPreference = 'Stop'
Set-Location (Split-Path $PSScriptRoot -Parent)
. "$PSScriptRoot\_tools.ps1"
stylua src
exit $LASTEXITCODE

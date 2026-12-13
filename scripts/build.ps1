$ErrorActionPreference = 'Stop'
Set-Location (Split-Path $PSScriptRoot -Parent)
. "$PSScriptRoot\_tools.ps1"
New-Item -ItemType Directory -Force -Path 'build' | Out-Null
rojo build default.project.json -o build/place.rbxl
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
Write-Host "已生成 build/place.rbxl。它只含仓库里的脚本，不要发布到测试体验。"

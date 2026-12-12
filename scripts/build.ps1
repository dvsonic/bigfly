$ErrorActionPreference = 'Stop'
Set-Location (Split-Path $PSScriptRoot -Parent)
New-Item -ItemType Directory -Force -Path 'build' | Out-Null
rojo build default.project.json -o build/place.rbxl
Write-Host "Built build/place.rbxl"

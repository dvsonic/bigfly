$ErrorActionPreference = 'Stop'
Set-Location (Split-Path $PSScriptRoot -Parent)
. "$PSScriptRoot\_tools.ps1"
Write-Host "在测试体验里用 Rojo 插件 Connect。只同步 src/ 映射的实例，场景和动画库留在 Studio。"
rojo serve default.project.json
exit $LASTEXITCODE

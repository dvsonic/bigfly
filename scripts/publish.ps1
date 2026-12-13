$ErrorActionPreference = 'Stop'
Set-Location (Split-Path $PSScriptRoot -Parent)
. "$PSScriptRoot\_tools.ps1"

function Import-DotEnv {
	param([string]$Path)
	if (-not (Test-Path $Path)) { return }
	Get-Content $Path | ForEach-Object {
		$line = $_.Trim()
		if (-not $line -or $line.StartsWith('#')) { return }
		$parts = $line -split '=', 2
		if ($parts.Count -ne 2) { return }
		Set-Item -Path "Env:$($parts[0].Trim())" -Value $parts[1].Trim().Trim('"').Trim("'")
	}
}

Import-DotEnv -Path '.env'

foreach ($name in 'RBXCLOUD_API_KEY', 'UNIVERSE_ID', 'PLACE_ID') {
	if ([string]::IsNullOrWhiteSpace((Get-Item "Env:$name" -ErrorAction SilentlyContinue).Value)) {
		throw "缺少 $name。请在 .env 中填写（参考 .env.example）。"
	}
}

$placeFile = Join-Path (Get-Location) 'bigfly.rbxl'
if (-not (Test-Path $placeFile)) {
	throw "找不到 $placeFile。请先在 Studio 里保存（或通过 MCP save_place）生成本地 place 文件。"
}

Write-Host "发布 $placeFile 到 Universe $env:UNIVERSE_ID / Place $env:PLACE_ID （published）"
rbxcloud experience publish `
	--filename $placeFile `
	--place-id $env:PLACE_ID `
	--universe-id $env:UNIVERSE_ID `
	--version-type published `
	--api-key $env:RBXCLOUD_API_KEY
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
Write-Host "发布完成。"

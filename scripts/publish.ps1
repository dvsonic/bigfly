$ErrorActionPreference = 'Stop'
Set-Location (Split-Path $PSScriptRoot -Parent)

function Import-DotEnv {
	param([string]$Path)
	if (-not (Test-Path $Path)) { return }
	Get-Content $Path | ForEach-Object {
		$line = $_.Trim()
		if (-not $line -or $line.StartsWith('#')) { return }
		$parts = $line -split '=', 2
		if ($parts.Count -ne 2) { return }
		$name = $parts[0].Trim()
		$value = $parts[1].Trim().Trim('"').Trim("'")
		Set-Item -Path "Env:$name" -Value $value
	}
}

Import-DotEnv -Path '.env'

$required = @('RBXCLOUD_API_KEY', 'UNIVERSE_ID', 'PLACE_ID')
foreach ($name in $required) {
	if (-not [string]::IsNullOrWhiteSpace((Get-Item "Env:$name" -ErrorAction SilentlyContinue).Value)) { continue }
	throw "Missing $name. Copy .env.example to .env and fill values, or set the environment variable."
}

& "$PSScriptRoot\build.ps1"
rbxcloud experience publish `
	--api-key $env:RBXCLOUD_API_KEY `
	--universe-id $env:UNIVERSE_ID `
	--place-id $env:PLACE_ID `
	--version-type published `
	--filename build/place.rbxl

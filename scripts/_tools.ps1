# 由其他脚本 dot-source。保证 Aftman 安装的工具（rojo、stylua、selene）在 PATH 中。
$aftmanBin = Join-Path $env:USERPROFILE '.aftman\bin'
if ((Test-Path $aftmanBin) -and (($env:PATH -split ';') -notcontains $aftmanBin)) {
	$env:PATH = "$aftmanBin;$env:PATH"
}

foreach ($tool in 'rojo', 'stylua', 'selene') {
	if (-not (Get-Command $tool -ErrorAction SilentlyContinue)) {
		throw "找不到 $tool。请确认已安装 Aftman（$aftmanBin 下应有 $tool.exe），并在仓库根目录运行 aftman install，然后重新打开 PowerShell。"
	}
}

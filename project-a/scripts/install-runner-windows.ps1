# Instala el runner de GitHub Actions en ESTE PC como servicio de Windows.
# Solo ASCII a proposito: Windows PowerShell 5.1 lee mal los acentos.
#
# Uso (PowerShell abierto con "Ejecutar como administrador"):
#   $env:RUNNER_TOKEN = "<token de 1 hora>"
#   iex (iwr -UseBasicParsing https://raw.githubusercontent.com/alexyoj123-tech/yt-personal/main/project-a/scripts/install-runner-windows.ps1).Content
#
# Se puede correr de nuevo si falla (por ejemplo, token vencido): reusa lo ya bajado.
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'   # sin barra de progreso: la descarga va mucho mas rapido
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$repoUrl = 'https://github.com/alexyoj123-tech/yt-personal'
$dir     = 'C:\actions-runner'
$token   = $env:RUNNER_TOKEN

$id = [Security.Principal.WindowsIdentity]::GetCurrent()
$esAdmin = (New-Object Security.Principal.WindowsPrincipal($id)).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $esAdmin) { throw 'Abre PowerShell con clic derecho > Ejecutar como administrador y pega el comando de nuevo.' }
if (-not $token)   { throw 'Falta el token: define primero $env:RUNNER_TOKEN = "..."' }

New-Item -ItemType Directory -Force -Path $dir | Out-Null

if (-not (Test-Path "$dir\config.cmd")) {
    $rel = Invoke-RestMethod 'https://api.github.com/repos/actions/runner/releases/latest' -Headers @{ 'User-Agent' = 'yt-personal-installer' }
    $ver = $rel.tag_name.TrimStart('v')
    $zip = "actions-runner-win-x64-$ver.zip"
    $url = "https://github.com/actions/runner/releases/download/v$ver/$zip"
    Write-Host "Bajando el runner $ver (unos 100 MB) ..."
    Invoke-WebRequest -Uri $url -OutFile "$dir\$zip"

    $m = [regex]::Match($rel.body, '<!-- BEGIN SHA win-x64 -->([0-9a-fA-F]{64})<!-- END SHA win-x64 -->')
    if ($m.Success) {
        $hash = (Get-FileHash "$dir\$zip" -Algorithm SHA256).Hash
        if ($hash -ne $m.Groups[1].Value.ToUpper()) { throw 'El hash del runner no coincide: la descarga esta corrupta. Corre el comando otra vez.' }
        Write-Host 'Hash SHA-256 verificado.'
    }
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    [System.IO.Compression.ZipFile]::ExtractToDirectory("$dir\$zip", $dir)
    Remove-Item "$dir\$zip"
} else {
    Write-Host 'El runner ya estaba descargado: se reutiliza.'
}

if (Test-Path "$dir\.runner") { throw "Ya hay un runner configurado en $dir. Nada que hacer." }

Set-Location $dir
& "$dir\config.cmd" --url $repoUrl --token $token --name 'hp-pavilion-x360' --labels 'apk-pc' --unattended --runasservice --replace
if ($LASTEXITCODE -ne 0) { throw 'config.cmd fallo. Lo mas comun: el token vencio (dura 1 hora). Pide uno nuevo y repite.' }

Write-Host ''
Get-Service 'actions.runner.*' | Format-Table Name, Status, StartType -AutoSize
Write-Host 'Listo: el runner quedo instalado como servicio y arranca solo con Windows.'

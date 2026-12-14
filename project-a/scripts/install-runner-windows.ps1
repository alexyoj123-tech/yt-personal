# Instala el runner de GitHub Actions en ESTE PC como servicio de Windows.
# Solo ASCII a proposito: Windows PowerShell 5.1 lee mal los acentos.
#
# Uso (CMD o PowerShell abiertos COMO ADMINISTRADOR), una sola linea:
#   powershell -NoProfile -ExecutionPolicy Bypass -Command "$env:RUNNER_TOKEN='<token de 1 hora>'; iex (iwr -UseBasicParsing https://raw.githubusercontent.com/alexyoj123-tech/yt-personal/main/project-a/scripts/install-runner-windows.ps1).Content"
#
# Se puede correr de nuevo cuantas veces haga falta: la descarga CONTINUA donde
# quedo y lo ya bajado se reutiliza. Si tu internet no deja bajar el runner desde
# aqui, bajalo con el navegador (el enlace sale en el mensaje de error), dejalo
# en Descargas o en C:\actions-runner y corre el comando otra vez.
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$repoUrl = 'https://github.com/alexyoj123-tech/yt-personal'
$dir     = 'C:\actions-runner'
$token   = $env:RUNNER_TOKEN

$id = [Security.Principal.WindowsIdentity]::GetCurrent()
$esAdmin = (New-Object Security.Principal.WindowsPrincipal($id)).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $esAdmin) { throw 'Abre CMD o PowerShell con clic derecho > Ejecutar como administrador y pega el comando de nuevo.' }
if (-not $token)   { throw 'Falta el token: define primero $env:RUNNER_TOKEN' }

New-Item -ItemType Directory -Force -Path $dir | Out-Null

function Test-ZipHash($path, $esperado) {
    if (-not (Test-Path $path)) { return $false }
    return ((Get-FileHash $path -Algorithm SHA256).Hash -eq $esperado)
}

if (-not (Test-Path "$dir\config.cmd")) {
    $rel = Invoke-RestMethod 'https://api.github.com/repos/actions/runner/releases/latest' -Headers @{ 'User-Agent' = 'yt-personal-installer' }
    $ver = $rel.tag_name.TrimStart('v')
    $zip = "actions-runner-win-x64-$ver.zip"
    $url = "https://github.com/actions/runner/releases/download/v$ver/$zip"
    $zipPath = "$dir\$zip"
    $m = [regex]::Match($rel.body, '<!-- BEGIN SHA win-x64 -->([0-9a-fA-F]{64})<!-- END SHA win-x64 -->')
    if (-not $m.Success) { throw 'No pude leer el hash oficial del runner: no se instala nada sin verificarlo.' }
    $esperado = $m.Groups[1].Value.ToUpper()
    $tamano = ($rel.assets | Where-Object { $_.name -eq $zip } | Select-Object -First 1).size

    # Por si ya lo bajaste a mano con el navegador
    $enDescargas = Join-Path $env:USERPROFILE "Downloads\$zip"
    if ((-not (Test-Path $zipPath)) -and (Test-Path $enDescargas)) { Copy-Item $enDescargas $zipPath }

    $tieneCurl = [bool](Get-Command curl.exe -ErrorAction SilentlyContinue)
    for ($i = 1; ($i -le 8) -and (-not (Test-ZipHash $zipPath $esperado)); $i++) {
        # Un archivo completo pero danado no se arregla "continuando": se borra y se empieza de cero.
        if ((Test-Path $zipPath) -and $tamano -and ((Get-Item $zipPath).Length -ge $tamano)) { Remove-Item $zipPath -Force }
        Write-Host "Bajando el runner $ver (unos 100 MB), intento $i de 8. Si se corta, continua donde quedo ..."
        $viejo = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
        if ($tieneCurl) {
            # Si baja a menos de 20 KB/s durante 45 s se corta y el siguiente intento CONTINUA.
            & curl.exe -L -C - --retry 3 --retry-delay 3 --connect-timeout 30 --speed-limit 20000 --speed-time 45 -o $zipPath $url
            if ($LASTEXITCODE -eq 33) { Remove-Item $zipPath -Force -ErrorAction SilentlyContinue }
        } else {
            try { Start-BitsTransfer -Source $url -Destination $zipPath } catch { Write-Host "BITS fallo: $_" }
        }
        $ErrorActionPreference = $viejo
    }
    if (-not (Test-ZipHash $zipPath $esperado)) {
        throw "No se pudo bajar el runner completo. Bajalo con el navegador desde $url y dejalo en Descargas o en $dir ; luego corre el comando otra vez."
    }
    Write-Host 'Runner descargado y hash SHA-256 verificado.'
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    [System.IO.Compression.ZipFile]::ExtractToDirectory($zipPath, $dir)
    Remove-Item $zipPath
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

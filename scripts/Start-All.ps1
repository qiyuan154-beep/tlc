$ErrorActionPreference = 'Stop'
$ProjectRoot = Split-Path -Parent $PSScriptRoot
$EnvPath = Join-Path $ProjectRoot '.env'
if (-not (Test-Path -LiteralPath $EnvPath)) { throw 'Missing .env. Run scripts\Setup.ps1 first.' }
$Config = [IO.File]::ReadAllText($EnvPath)
$PortMatch = [regex]::Match($Config, '(?m)^PGPORT=(\d+)\s*$')
$UrlMatch = [regex]::Match($Config, '(?m)^DATABASE_URL=.*@127\.0\.0\.1:(\d+)/')
if (-not $PortMatch.Success -or -not $UrlMatch.Success) { throw 'Check PGPORT and DATABASE_URL in .env.' }
$PgPort = [int]$PortMatch.Groups[1].Value
if ($PgPort -ne [int]$UrlMatch.Groups[1].Value) { throw 'PGPORT and DATABASE_URL use different ports in .env.' }
$ApiPortMatch = [regex]::Match($Config, '(?m)^API_PORT=(\d+)\s*$')
$WebPortMatch = [regex]::Match($Config, '(?m)^WEB_PORT=(\d+)\s*$')
$ApiPort = if ($ApiPortMatch.Success) { [int]$ApiPortMatch.Groups[1].Value } else { 3000 }
$WebPort = if ($WebPortMatch.Success) { [int]$WebPortMatch.Groups[1].Value } else { 5173 }
& (Join-Path $PSScriptRoot 'Start-Postgres.ps1') -Port $PgPort
$Node = (Get-Command node.exe -ErrorAction Stop).Source
$Stamp = Get-Date -Format 'yyyyMMdd-HHmmss-fff'
$LogDir = Join-Path $ProjectRoot 'runtime\logs'
$ApiUrl = "http://127.0.0.1:$ApiPort/api/health"
$WebUrl = "http://127.0.0.1:$WebPort/"
$ApiReady = $false
try { $Health = Invoke-RestMethod -Uri $ApiUrl -TimeoutSec 2; $ApiReady = $Health.data.status -eq 'ok' -and $Health.data.database -eq 'tlc_analytics' } catch { }
if (-not $ApiReady) {
  $ApiOut = Join-Path $LogDir "api-$Stamp.out.log"; $ApiErr = Join-Path $LogDir "api-$Stamp.err.log"
  Start-Process -FilePath $Node -ArgumentList @('backend/src/server.js') -WorkingDirectory $ProjectRoot -WindowStyle Hidden -RedirectStandardOutput $ApiOut -RedirectStandardError $ApiErr
}
for ($Attempt = 0; $Attempt -lt 40 -and -not $ApiReady; $Attempt++) {
  try {
    $Health = Invoke-RestMethod -Uri $ApiUrl -TimeoutSec 2
    if ($Health.data.status -eq 'ok' -and $Health.data.database -eq 'tlc_analytics') { $ApiReady = $true; break }
  } catch { }
  Start-Sleep -Milliseconds 500
}
if (-not $ApiReady) { throw "API did not become ready. Check $ApiErr" }
$WebReady = $false
try { $WebReady = (Invoke-WebRequest -Uri $WebUrl -UseBasicParsing -TimeoutSec 2).StatusCode -eq 200 } catch { }
if (-not $WebReady) {
  $WebOut = Join-Path $LogDir "web-$Stamp.out.log"; $WebErr = Join-Path $LogDir "web-$Stamp.err.log"
  $Vite = Join-Path $ProjectRoot 'frontend\node_modules\vite\bin\vite.js'
  if (-not (Test-Path -LiteralPath $Vite)) { throw 'Vite is missing. Run scripts\Setup.ps1 first.' }
  Start-Process -FilePath $Node -ArgumentList @($Vite,'--host','127.0.0.1','--port',"$WebPort",'--strictPort') -WorkingDirectory (Join-Path $ProjectRoot 'frontend') -WindowStyle Hidden -RedirectStandardOutput $WebOut -RedirectStandardError $WebErr
}
for ($Attempt = 0; $Attempt -lt 40 -and -not $WebReady; $Attempt++) {
  try { $WebReady = (Invoke-WebRequest -Uri $WebUrl -UseBasicParsing -TimeoutSec 2).StatusCode -eq 200 } catch { }
  if (-not $WebReady) { Start-Sleep -Milliseconds 500 }
}
if (-not $WebReady) { throw "Web app did not become ready. Check $WebErr" }
Write-Host "API ready: $ApiUrl; web ready: $WebUrl" -ForegroundColor Green


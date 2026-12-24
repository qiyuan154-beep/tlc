param([int]$Port = 15432)
$ErrorActionPreference = 'Stop'
$ProjectRoot = Split-Path -Parent $PSScriptRoot
$PgRoot = Join-Path $ProjectRoot 'runtime\postgres'
$DataDir = Join-Path $PgRoot 'data'
$LogPath = Join-Path $ProjectRoot ('runtime\logs\postgres-' + (Get-Date -Format 'yyyyMMdd-HHmmss-fff') + '.log')
$PgBin = 'C:\Program Files\PostgreSQL\18\bin'
if (-not (Test-Path -LiteralPath (Join-Path $PgBin 'postgres.exe'))) {
  $PgConfig = Get-Command pg_config -ErrorAction Stop
  $PgBin = Split-Path -Parent $PgConfig.Source
}
New-Item -ItemType Directory -Force -Path $PgRoot,(Split-Path -Parent $LogPath) | Out-Null
if (-not (Test-Path -LiteralPath (Join-Path $DataDir 'PG_VERSION'))) {
  & (Join-Path $PgBin 'initdb.exe') -D $DataDir -E UTF8 --auth=trust --username=postgres
  if ($LASTEXITCODE -ne 0) { throw 'initdb failed.' }
}
& (Join-Path $PgBin 'pg_ctl.exe') -D $DataDir status 2>&1 | Out-Null
if ($LASTEXITCODE -ne 0) {
  & (Join-Path $PgBin 'pg_ctl.exe') -D $DataDir -l $LogPath -o "-p $Port -h 127.0.0.1" start
  if ($LASTEXITCODE -ne 0) { throw "PostgreSQL failed to start. See $LogPath" }
}
$RoleExists = & (Join-Path $PgBin 'psql.exe') -h 127.0.0.1 -p $Port -U postgres -d postgres -tAc "SELECT 1 FROM pg_roles WHERE rolname='tlc_app'"
if (-not $RoleExists) { & (Join-Path $PgBin 'psql.exe') -h 127.0.0.1 -p $Port -U postgres -d postgres -v ON_ERROR_STOP=1 -c 'CREATE ROLE tlc_app LOGIN;' }
$DbExists = & (Join-Path $PgBin 'psql.exe') -h 127.0.0.1 -p $Port -U postgres -d postgres -tAc "SELECT 1 FROM pg_database WHERE datname='tlc_analytics'"
if (-not $DbExists) { & (Join-Path $PgBin 'createdb.exe') -h 127.0.0.1 -p $Port -U postgres -O tlc_app tlc_analytics }
Write-Host "PostgreSQL is ready: 127.0.0.1:$Port / tlc_analytics" -ForegroundColor Green


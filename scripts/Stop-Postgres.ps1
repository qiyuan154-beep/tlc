$ErrorActionPreference = 'Stop'
$ProjectRoot = Split-Path -Parent $PSScriptRoot
$DataDir = Join-Path $ProjectRoot 'runtime\postgres\data'
$PgBin = 'C:\Program Files\PostgreSQL\18\bin'
if (-not (Test-Path -LiteralPath (Join-Path $PgBin 'pg_ctl.exe'))) { $PgBin = Split-Path -Parent (Get-Command pg_config -ErrorAction Stop).Source }
if (Test-Path -LiteralPath (Join-Path $DataDir 'PG_VERSION')) { & (Join-Path $PgBin 'pg_ctl.exe') -D $DataDir stop -m fast }


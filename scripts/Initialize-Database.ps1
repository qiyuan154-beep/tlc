$ErrorActionPreference = 'Stop'
$ProjectRoot = Split-Path -Parent $PSScriptRoot
Set-Location -LiteralPath $ProjectRoot
$env:PYTHONPATH = Join-Path $ProjectRoot 'python\src'
& (Join-Path $PSScriptRoot 'Start-Postgres.ps1')
$PythonExe = Join-Path $ProjectRoot '.venv\Scripts\python.exe'
if (-not (Test-Path -LiteralPath $PythonExe)) { throw 'Python virtual environment is missing. Run scripts\Setup.ps1 first.' }
& $PythonExe -m tlc_pipeline.cli init-db
if ($LASTEXITCODE -ne 0) { throw 'Database schema initialization failed.' }
& $PythonExe -m tlc_pipeline.cli validate
if ($LASTEXITCODE -ne 0) { throw 'Database validation failed.' }


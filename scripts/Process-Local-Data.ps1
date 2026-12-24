param(
  [string]$Months='2025-01',
  [int]$SampleRows=20000,
  [int]$SimulationTrips=5000,
  [int]$Seed=20251103
)

$ErrorActionPreference = 'Stop'
$ProjectRoot = Split-Path -Parent $PSScriptRoot
$PythonExe = Join-Path $ProjectRoot '.venv\Scripts\python.exe'

Set-Location -LiteralPath $ProjectRoot
$env:PYTHONPATH = Join-Path $ProjectRoot 'python\src'

if (-not (Test-Path -LiteralPath $PythonExe)) {
  throw 'Python virtual environment is missing. Run scripts\Setup.ps1 first.'
}

function Invoke-Tlc {
  param([string[]]$CliArguments)
  & $PythonExe -m tlc_pipeline.cli @CliArguments
  if ($LASTEXITCODE -ne 0) {
    throw "TLC command failed: $($CliArguments -join ' ')"
  }
}

& (Join-Path $PSScriptRoot 'Start-Postgres.ps1')

Invoke-Tlc @('register-local','--months',$Months)
Invoke-Tlc @('prepare-zones')
Invoke-Tlc @('inspect')
Invoke-Tlc @('aggregate')
Invoke-Tlc @('sample','--target',"$SampleRows",'--seed',"$Seed")
Invoke-Tlc @('init-db')
Invoke-Tlc @('load','--seed',"$Seed")
Invoke-Tlc @('simulate','--target',"$SimulationTrips",'--seed',"$Seed")
Invoke-Tlc @('experiment')
Invoke-Tlc @('validate')

Write-Host 'Local data pipeline completed: register, inspect, aggregate, sample, load, simulate, experiment, validate.' -ForegroundColor Green

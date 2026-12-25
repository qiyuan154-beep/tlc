param([string]$Months='2025-01',[int]$SampleRows=20000,[int]$SimulationTrips=5000,[int]$Seed=20251103)
$ErrorActionPreference = 'Stop'
$ProjectRoot = Split-Path -Parent $PSScriptRoot
Set-Location -LiteralPath $ProjectRoot
$PythonExe = Join-Path $ProjectRoot '.venv\Scripts\python.exe'
if (-not (Test-Path -LiteralPath $PythonExe)) { throw 'Python virtual environment is missing. Run scripts\Setup.ps1 first.' }
& $PythonExe -m tlc_pipeline.cli download --months $Months
& $PythonExe -m tlc_pipeline.cli prepare-zones
& $PythonExe -m tlc_pipeline.cli inspect
& $PythonExe -m tlc_pipeline.cli aggregate
& $PythonExe -m tlc_pipeline.cli sample --target $SampleRows --seed $Seed
& $PythonExe -m tlc_pipeline.cli init-db
& $PythonExe -m tlc_pipeline.cli load --seed $Seed
& $PythonExe -m tlc_pipeline.cli simulate --target $SimulationTrips --seed $Seed
& $PythonExe -m tlc_pipeline.cli experiment
& $PythonExe -m tlc_pipeline.cli validate
Write-Host 'Small end-to-end pipeline completed. You may now increase SampleRows to 2500000 and SimulationTrips to 1000000.' -ForegroundColor Green


$ErrorActionPreference = 'Stop'
$ProjectRoot = Split-Path -Parent $PSScriptRoot
Set-Location -LiteralPath $ProjectRoot
& '.\.venv\Scripts\python.exe' -m pytest --basetemp 'runtime\pytest-temp'
npm --prefix backend test
npm --prefix backend run check
npm --prefix frontend run build
Write-Host 'Static checks, unit tests, and the frontend production build passed.' -ForegroundColor Green


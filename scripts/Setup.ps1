param([switch]$SkipNode)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$ProjectRoot = Split-Path -Parent $PSScriptRoot
$VenvDir = Join-Path $ProjectRoot '.venv'
$PythonExe = Join-Path $VenvDir 'Scripts\python.exe'
$PipTemp = Join-Path $ProjectRoot 'runtime\pip-temp'

function Assert-NativeSuccess {
  param([string]$Step)
  if ($LASTEXITCODE -ne 0) {
    throw "$Step failed (exit code $LASTEXITCODE)."
  }
}

Set-Location -LiteralPath $ProjectRoot
New-Item -ItemType Directory -Force -Path $PipTemp | Out-Null
$env:TEMP = $PipTemp
$env:TMP = $PipTemp

if (-not (Test-Path -LiteralPath $PythonExe)) {
  Write-Host '[1/5] Creating Python virtual environment...'
  python -m venv $VenvDir
  Assert-NativeSuccess 'python -m venv'
} else {
  Write-Host '[1/5] Existing Python virtual environment found; repairing in place.'
}

Write-Host '[2/5] Checking pip...'
& $PythonExe -m pip --version *> $null
if ($LASTEXITCODE -ne 0) {
  python -m pip --python $VenvDir install pip
  Assert-NativeSuccess 'pip bootstrap'
}

Write-Host '[3/5] Installing Python dependencies and TLC CLI...'
& $PythonExe -m pip install --upgrade pip
if ($LASTEXITCODE -ne 0) {
  Write-Host 'The virtual environment pip is damaged; repairing it with the system pip.' -ForegroundColor Yellow
  python -m pip --python $VenvDir install --upgrade --force-reinstall pip
  Assert-NativeSuccess 'pip repair'
  & $PythonExe -m pip --version
  Assert-NativeSuccess 'repaired pip self-check'
}
& $PythonExe -m pip install -e '.[dev]'
Assert-NativeSuccess 'Python dependency installation'

if (-not $SkipNode) {
  Write-Host '[4/5] Installing backend and frontend dependencies...'
  Push-Location -LiteralPath (Join-Path $ProjectRoot 'backend')
  try {
    npm ci --install-links=false
    Assert-NativeSuccess 'backend npm ci'
  } finally {
    Pop-Location
  }
  Push-Location -LiteralPath (Join-Path $ProjectRoot 'frontend')
  try {
    npm ci --install-links=false
    Assert-NativeSuccess 'frontend npm ci'
  } finally {
    Pop-Location
  }
} else {
  Write-Host '[4/5] Node installation skipped.'
}

Write-Host '[5/5] Preparing local configuration...'
if (-not (Test-Path -LiteralPath (Join-Path $ProjectRoot '.env'))) {
  Copy-Item -LiteralPath (Join-Path $ProjectRoot '.env.example') -Destination (Join-Path $ProjectRoot '.env')
}

& $PythonExe -m tlc_pipeline.cli doctor
Assert-NativeSuccess 'TLC CLI self-check'
Write-Host 'Setup completed successfully.' -ForegroundColor Green


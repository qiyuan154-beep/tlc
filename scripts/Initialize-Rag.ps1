$ErrorActionPreference = 'Stop'
$ProjectRoot = Split-Path -Parent $PSScriptRoot
Set-Location -LiteralPath $ProjectRoot
& (Join-Path $PSScriptRoot 'Start-Postgres.ps1')
if ($LASTEXITCODE -ne 0) { throw 'PostgreSQL could not start' }
$PgBin = 'C:\Program Files\PostgreSQL\18\bin'
& (Join-Path $PgBin 'psql.exe') -h 127.0.0.1 -p 15432 -U postgres -d tlc_analytics -v ON_ERROR_STOP=1 -c 'CREATE EXTENSION IF NOT EXISTS vector'
if ($LASTEXITCODE -ne 0) { throw 'pgvector extension setup failed' }
$Python = Join-Path $ProjectRoot '.venv\Scripts\python.exe'
& $Python (Join-Path $PSScriptRoot 'build_rag_corpus.py')
if ($LASTEXITCODE -ne 0) { throw 'RAG corpus import failed' }
& $Python (Join-Path $PSScriptRoot 'prepare_embedding_model.py')
if ($LASTEXITCODE -ne 0) { throw 'Embedding model setup failed' }
& $Python (Join-Path $PSScriptRoot 'embed_rag.py')
if ($LASTEXITCODE -ne 0) { throw 'Embedding failed; rerun to resume unfinished rows' }
& $Python (Join-Path $PSScriptRoot 'evaluate_rag.py')
if ($LASTEXITCODE -ne 0) { throw 'RAG evaluation failed' }

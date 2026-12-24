"""Encode one search question with the same model as scripts/embed_rag.py."""
import json
import os
import sys
from pathlib import Path

os.environ.setdefault("HF_ENDPOINT", "https://hf-mirror.com")
from fastembed import TextEmbedding

if len(sys.argv) != 2 or len(sys.argv[1]) > 500:
    raise SystemExit("usage: query_embed.py <question (max 500 chars)>")
cache_dir=Path(__file__).resolve().parents[1] / "runtime" / "model_cache"
vector = next(iter(TextEmbedding("BAAI/bge-small-zh-v1.5",cache_dir=str(cache_dir),local_files_only=True).query_embed([sys.argv[1]])))
print(json.dumps([round(float(x), 6) for x in vector]))

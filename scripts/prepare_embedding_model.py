"""Install the W12 embedding model in a project-local cache on Windows."""
from pathlib import Path
import os
import requests
from huggingface_hub import snapshot_download

ROOT=Path(__file__).resolve().parents[1]
CACHE=ROOT/'runtime'/'model_cache'
CACHE.mkdir(parents=True,exist_ok=True)
os.environ.setdefault('HF_ENDPOINT','https://hf-mirror.com')
snapshot=Path(snapshot_download(repo_id='Qdrant/bge-small-zh-v1.5',cache_dir=str(CACHE),
    allow_patterns=['config.json','special_tokens_map.json','tokenizer.json','tokenizer_config.json']))
model=snapshot/'model_optimized.onnx'
if not model.exists() or model.stat().st_size<90_000_000:
    url='https://hf-mirror.com/Qdrant/bge-small-zh-v1.5/resolve/main/model_optimized.onnx'
    partial=model.with_suffix('.onnx.part')
    with requests.get(url,stream=True,timeout=120) as response:
        response.raise_for_status()
        expected=int(response.headers.get('content-length','0'))
        with partial.open('wb') as output:
            for block in response.iter_content(1024*1024):
                if block: output.write(block)
    if expected and partial.stat().st_size!=expected:
        raise RuntimeError('embedding model download is incomplete')
    partial.replace(model)
from fastembed import TextEmbedding
vector=next(iter(TextEmbedding('BAAI/bge-small-zh-v1.5',cache_dir=str(CACHE),local_files_only=True).query_embed(['test'])))
if len(vector)!=512: raise RuntimeError('unexpected model dimension')
print(f'embedding model ready: {model.stat().st_size} bytes, 512 dimensions')

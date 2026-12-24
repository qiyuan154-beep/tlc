"""Refresh the course BM25 term table and vector/BM25/RRF evaluation."""
from pathlib import Path
import os
import psycopg
from dotenv import dotenv_values

ROOT=Path(__file__).resolve().parents[1]
dsn=os.environ.get('DATABASE_URL') or dotenv_values(ROOT/'.env').get('DATABASE_URL')
if not dsn: raise SystemExit('DATABASE_URL is required')
with psycopg.connect(dsn,autocommit=True) as conn:
    for name in ('20_rag_bm25.sql','21_rag_eval.sql'):
        conn.execute((ROOT/'sql'/name).read_text(encoding='utf-8'))
    for row in conn.execute('SELECT method,questions,recall_at_5,mrr_at_10,ndcg_at_5 FROM rag.eval ORDER BY method'):
        print(*row)

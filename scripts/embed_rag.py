# =============================================================
# 项目检索管道 · 第 1 步：给段落和问题算向量
# =============================================================
# 用的是课上同一个开源嵌入模型 BAAI/bge-small-zh-v1.5（512 维，MIT 许可），在本机运行，
# 文本不会发到外部服务。首次运行会下载约 100 MB 的模型，之后不需要联网。
#
# 在【终端】里运行，不是在 DBeaver 里：
#   Windows 用「命令提示符」或 PowerShell，macOS 用「终端」。
#   先用 cd 进入本文件所在的文件夹（怎么打开终端、怎么进入，见同目录 README.md 第二节）。
#
# 安装（只需一次，在终端里执行）：
#   Windows：python -m pip install fastembed "psycopg[binary]"
#   macOS：  python3 -m pip install fastembed "psycopg[binary]"
#   国内网络慢：在上面命令末尾加  -i https://pypi.tuna.tsinghua.edu.cn/simple
#
# 运行（在终端里执行）：
#   Windows：python 1_算向量.py --dsn "host=localhost dbname=你们的库 user=postgres password=你的密码"
#   macOS：  python3 1_算向量.py --dsn "dbname=你们的库"          （Postgres.app 免密）
#   Windows 提示找不到 python 时，把 python 换成 py。
#
# 只给 emb 还是空的行算向量；改了段落文本后，先把那几行的 emb 设为 NULL 再运行。
# 换嵌入模型时，段落和问题必须全部重算（同一个模型编码，距离才有意义）。
# =============================================================
import argparse
import os
import sys
from pathlib import Path
from dotenv import dotenv_values

os.environ.setdefault("HF_ENDPOINT", "https://hf-mirror.com")   # 国内访问 Hugging Face 较慢，默认走镜像

import psycopg
from fastembed import TextEmbedding

MODEL = "BAAI/bge-small-zh-v1.5"


def to_vector(v):
    return "[" + ",".join(f"{x:.6f}" for x in v) + "]"


def fill(conn, model, table, key, text_col, as_query):
    rows = conn.execute(f"SELECT {key}, {text_col} FROM rag.{table} WHERE emb IS NULL ORDER BY {key}").fetchall()
    if not rows:
        print(f"rag.{table}：没有需要计算的行")
        return
    texts = [r[1] for r in rows]
    # 问题用 query_embed，段落用 passage_embed——bge 模型对两者的处理不同，课上的数据也是这样算的
    vecs = model.query_embed(texts) if as_query else model.passage_embed(texts)
    with conn.cursor() as cur:
        for index, ((k, _), v) in enumerate(zip(rows, vecs), 1):
            cur.execute(f"UPDATE rag.{table} SET emb = %s::vector, embedding_model = %s WHERE {key} = %s", (to_vector(v), MODEL, k))
            if index % 32 == 0:
                conn.commit()
    conn.commit()
    print(f"rag.{table}：算好 {len(rows)} 行")


def main():
    ap = argparse.ArgumentParser(description="给 rag.chunk 和 rag.query 算向量")
    ap.add_argument("--dsn", help="默认读取项目 .env 的 DATABASE_URL")
    args = ap.parse_args()
    dsn = args.dsn or os.environ.get("DATABASE_URL") or dotenv_values(Path(__file__).resolve().parents[1] / ".env").get("DATABASE_URL")
    if not dsn:
        sys.exit("DATABASE_URL is required")

    try:
        conn = psycopg.connect(dsn)
        conn.execute("SELECT 1 FROM rag.chunk LIMIT 1")
    except psycopg.errors.UndefinedTable:
        sys.exit("没有 rag.chunk：先执行 0_建表.sql，并放进你们的材料。")
    except psycopg.OperationalError as e:
        sys.exit(f"连不上数据库，检查 --dsn（见 README 第二节）：{e}")
    cache_dir = Path(__file__).resolve().parents[1] / "runtime" / "model_cache"
    cache_dir.mkdir(parents=True, exist_ok=True)
    model = TextEmbedding(MODEL, cache_dir=str(cache_dir), local_files_only=True)
    with conn:
        fill(conn, model, "chunk", "chunk_id", "body", as_query=False)
        fill(conn, model, "query", "query_id", "question", as_query=True)


if __name__ == "__main__":
    main()

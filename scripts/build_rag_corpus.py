"""Import page-cited official TLC passages and a fixed, source-checked W12 qrels set."""
from __future__ import annotations

import hashlib
import json
import os
import re
from pathlib import Path

import psycopg
from dotenv import dotenv_values
from pypdf import PdfReader

ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / "data" / "knowledge_sources"
DICTIONARY = "dictionaries/hvfhs_trip_data_dictionary_2025.pdf"
QUESTIONS = [
    ("request_datetime", "Which field records when the passenger first requested a pickup?"),
    ("on_scene_datetime", "When did the driver arrive at the pickup location, and which trips report that field?"),
    ("pickup_datetime", "What is the actual pickup timestamp field called?"),
    ("dropoff_datetime", "Which timestamp marks the end of a passenger trip?"),
    ("PULocationID", "Which TLC Taxi Zone identifier represents where a trip began?"),
    ("DOLocationID", "How do I find the zone where a trip ended?"),
    ("trip_miles", "Is the passenger trip distance measured in miles, and which column contains it?"),
    ("trip_time", "What unit is used for passenger trip duration?"),
    ("base_passenger_fare", "Does base passenger fare include tolls and tips?"),
    ("bcf", "Which field is the Black Car Fund charge?"),
    ("sales_tax", "Where is New York State sales tax recorded?"),
    ("airport_fee", "What airport fee applies to LaGuardia, Newark and JFK trips?"),
    ("driver_pay", "Does driver pay include tolls, tips or taxes?"),
    ("shared_request_flag", "How can I tell whether a passenger agreed to a pooled ride?"),
    ("shared_match_flag", "How can I tell whether two separately booked passengers actually shared a vehicle?"),
    ("wav_request_flag", "Which flag says the rider requested a wheelchair accessible vehicle?"),
    ("wav_match_flag", "Which flag says the trip occurred in a wheelchair accessible vehicle?"),
    ("cbd_congestion_fee", "When did the Congestion Relief Zone trip charge begin, and what field stores it?"),
]


def compact(value: str) -> str:
    return re.sub(r"\s+", " ", value).strip()


def passages(value: str, width: int = 280):
    words = compact(value).split()
    current = []
    for word in words:
        if current and len(" ".join([*current, word])) > width:
            yield " ".join(current)
            current = current[-5:]
        current.append(word)
    if current:
        yield " ".join(current)


def sha(value: str) -> str:
    return hashlib.sha256(value.encode("utf-8")).hexdigest()


def main():
    dsn = os.environ.get("DATABASE_URL") or dotenv_values(ROOT / ".env").get("DATABASE_URL")
    if not dsn:
        raise SystemExit("DATABASE_URL is required")
    manifest = json.loads((SOURCE / "manifest.json").read_text(encoding="utf-8"))
    with psycopg.connect(dsn) as conn:
        conn.execute((ROOT / "sql" / "19_rag_schema.sql").read_text(encoding="utf-8"))
        field_chunks = {}
        for item in manifest:
            rel = item["file"]
            pdf = SOURCE / rel
            if not pdf.exists():
                raise FileNotFoundError(pdf)
            pdf_sha = hashlib.sha256(pdf.read_bytes()).hexdigest()
            if pdf_sha != item["sha256"]:
                raise ValueError(f"SHA-256 mismatch: {rel}")
            reader = PdfReader(pdf)
            document_id = conn.execute("""INSERT INTO rag.document(document_key,title,source_uri,source_sha256,source_type,page_count)
                VALUES(%s,%s,%s,%s,%s,%s) ON CONFLICT(document_key) DO UPDATE SET
                title=excluded.title,source_uri=excluded.source_uri,source_sha256=excluded.source_sha256,
                page_count=excluded.page_count RETURNING document_id""",
                (rel,pdf.stem,item["url"],pdf_sha,rel.split("/")[0],len(reader.pages))).fetchone()[0]
            for page_no,page in enumerate(reader.pages,1):
                text = page.extract_text() or ""
                for n,body in enumerate(passages(text),1):
                    key = f"{rel}#p{page_no}:c{n}"
                    conn.execute("""INSERT INTO rag.chunk(chunk_key,document_id,page_number,body,body_sha256)
                        VALUES(%s,%s,%s,%s,%s) ON CONFLICT(chunk_key) DO UPDATE SET
                        body=excluded.body,body_sha256=excluded.body_sha256,
                        emb=CASE WHEN rag.chunk.body_sha256=excluded.body_sha256 THEN rag.chunk.emb ELSE NULL END,
                        embedding_model=CASE WHEN rag.chunk.body_sha256=excluded.body_sha256 THEN rag.chunk.embedding_model ELSE NULL END""",
                        (key,document_id,page_no,body,sha(body)))
                if rel == DICTIONARY and page_no == 1:
                    starts = [(m.start(),name) for name,_ in QUESTIONS
                              for m in [re.search(r"(?m)^"+re.escape(name)+r"\b",text)] if m]
                    starts.sort()
                    if len(starts) != len(QUESTIONS):
                        raise ValueError("Dictionary field anchors are missing; inspect the source PDF")
                    for i,(start,name) in enumerate(starts):
                        end = starts[i+1][0] if i+1<len(starts) else len(text)
                        body = compact(text[start:end])[:450]
                        key=f"{rel}#field:{name}"
                        chunk_id=conn.execute("""INSERT INTO rag.chunk(chunk_key,document_id,page_number,body,body_sha256)
                            VALUES(%s,%s,1,%s,%s) ON CONFLICT(chunk_key) DO UPDATE SET
                            body=excluded.body,body_sha256=excluded.body_sha256,
                            emb=CASE WHEN rag.chunk.body_sha256=excluded.body_sha256 THEN rag.chunk.emb ELSE NULL END,
                            embedding_model=CASE WHEN rag.chunk.body_sha256=excluded.body_sha256 THEN rag.chunk.embedding_model ELSE NULL END
                            RETURNING chunk_id""",(key,document_id,body,sha(body))).fetchone()[0]
                        field_chunks[name]=chunk_id
        for query_id,(field,question) in enumerate(QUESTIONS,1):
            conn.execute("""INSERT INTO rag.query(query_id,question) VALUES(%s,%s)
                ON CONFLICT(query_id) DO UPDATE SET question=excluded.question,
                emb=CASE WHEN rag.query.question=excluded.question THEN rag.query.emb ELSE NULL END""",
                (query_id,question))
            conn.execute("INSERT INTO rag.qrels(query_id,chunk_id) VALUES(%s,%s) ON CONFLICT DO NOTHING",
                         (query_id,field_chunks[field]))
        count=conn.execute("SELECT count(*) FROM rag.chunk").fetchone()[0]
        print(f"official documents={len(manifest)} passages={count} labeled questions={len(QUESTIONS)}")


if __name__ == "__main__":
    main()

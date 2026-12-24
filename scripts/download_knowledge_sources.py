"""Fetch the official text corpus used by the TLC retrieval experiments.

Only source documents are saved. No generated text is labelled as official.
Run from the project root with the virtual environment's Python interpreter.
"""

from __future__ import annotations

import hashlib
import json
import time
from datetime import datetime, timezone
from pathlib import Path
from urllib.request import Request, urlopen

from pypdf import PdfReader


ROOT = Path(__file__).resolve().parents[1]
DEST = ROOT / "data" / "knowledge_sources"
TLC = "https://www.nyc.gov/assets/tlc/downloads/pdf/"

# Selected for the project's 2024-2025 HVFHV data and retrieval questions.
SOURCES = [
    ("dictionaries", "hvfhs_trip_data_dictionary_2025.pdf", TLC + "data_dictionary_trip_records_hvfhs.pdf", "HVFHV field definitions; published 2025-03-18"),
    ("dictionaries", "trip_record_user_guide_2019.pdf", TLC + "trip_record_user_guide.pdf", "TLC trip-record interpretation and limitations"),
    ("dictionaries", "monthly_indicators_dictionary.pdf", TLC + "data_dictionary_monthly_indicators.pdf", "Monthly indicator definitions"),
    ("reports", "tlc_annual_report_2024.pdf", TLC + "annual_report_2024.pdf", "TLC 2024 annual report"),
    ("reports", "tlc_annual_report_2025.pdf", TLC + "annual_report_2025.pdf", "TLC 2025 annual report"),
    ("reports", "fhv_license_review_2024_02.pdf", TLC + "license-pause-report-2024-02.pdf", "FHV license review, February 2024"),
    ("reports", "fhv_license_review_2025_02.pdf", TLC + "license-pause-report-2025-02.pdf", "FHV license review, February 2025"),
    ("reports", "ofs_annual_report_2024.pdf", TLC + "ofs_annual_report_2024.pdf", "Office of Financial Stability annual report 2024"),
    ("reports", "driver_expense_report_2024.pdf", TLC + "driver_expense_report.pdf", "Driver expense study published for 2024-2025 pay discussion"),
    ("reports", "driver_supplemental_report_2025.pdf", TLC + "driver_supplemental_report.pdf", "Supplemental driver expense report"),
    ("reports", "tlc_strategic_plan_2025.pdf", TLC + "strategic_plan_2025.pdf", "TLC strategic plan 2025"),
    ("policy", "driver_pay_notice_2024_02.pdf", TLC + "industry-notices/industry_notice_24_02_english.pdf", "2024 high-volume driver pay notice"),
    ("policy", "congestion_notice_2024_10.pdf", TLC + "industry-notices/industry_notice_24_10_english.pdf", "Notice for congestion pricing starting 2025-01-05"),
    ("policy", "driver_pay_rules_2025_06.pdf", TLC + "driver_pay_rules_6_6_25.pdf", "Driver pay rules adopted June 2025"),
    ("policy", "fhv_wait_time_rules_2025_01.pdf", TLC + "proposed_amendment_of_wait_time_restrictions_for_hvfhs.pdf", "FHV wait-time restrictions adopted January 2025"),
    ("policy", "green_rides_initiative_2023.pdf", TLC + "green_rides_initiative_10_30_23.pdf", "Green Rides policy background applicable during 2024-2025"),
]


def download_one(category: str, filename: str, url: str, description: str) -> dict:
    folder = DEST / category
    folder.mkdir(parents=True, exist_ok=True)
    path = folder / filename
    temp = path.with_suffix(path.suffix + ".part")
    if path.exists() and path.read_bytes()[:5] == b"%PDF-":
        status = "existing"
    else:
        last_error = None
        for attempt in range(3):
            try:
                req = Request(url, headers={"User-Agent": "TLC-course-project/1.0 (official-source-archive)"})
                with urlopen(req, timeout=45) as response, temp.open("wb") as target:
                    while chunk := response.read(1024 * 1024):
                        target.write(chunk)
                with temp.open("rb") as check:
                    if check.read(5) != b"%PDF-":
                        raise ValueError("Response is not a PDF")
                temp.replace(path)
                status = "downloaded"
                break
            except Exception as exc:
                last_error = str(exc)
                temp.unlink(missing_ok=True)
                if attempt < 2:
                    time.sleep(2 * (attempt + 1))
        else:
            return {"file": f"{category}/{filename}", "url": url, "description": description,
                    "status": "failed", "error": last_error}
    digest = hashlib.sha256()
    with path.open("rb") as source:
        while chunk := source.read(1024 * 1024):
            digest.update(chunk)
    return {"file": f"{category}/{filename}", "url": url, "description": description,
            "status": status, "bytes": path.stat().st_size, "sha256": digest.hexdigest(),
            "downloaded_or_checked_at": datetime.now(timezone.utc).isoformat()}


def main() -> None:
    DEST.mkdir(parents=True, exist_ok=True)
    records = []
    for number, source in enumerate(SOURCES, 1):
        result = download_one(*source)
        if result["status"] != "failed":
            pdf_path = DEST / result["file"]
            text_path = DEST / "text" / Path(result["file"]).with_suffix(".txt")
            try:
                reader = PdfReader(pdf_path)
                if not reader.pages:
                    raise ValueError("PDF has no pages")
                extracted = "\n\n".join(page.extract_text() or "" for page in reader.pages)
                text_path.parent.mkdir(parents=True, exist_ok=True)
                text_path.write_text(extracted, encoding="utf-8")
                result.update(pages=len(reader.pages), text_file=str(text_path.relative_to(DEST)).replace("\\", "/"),
                              text_chars=len(extracted), text_status="extracted" if extracted.strip() else "no_extractable_text")
            except Exception as exc:
                result.update(text_status="failed", text_error=str(exc))
        records.append(result)
        print(f"{number}/{len(SOURCES)} {result['status']}: {result['file']}", flush=True)
        (DEST / "manifest.json").write_text(json.dumps(records, ensure_ascii=False, indent=2), encoding="utf-8")
    failed = sum(row["status"] == "failed" or row.get("text_status") != "extracted" for row in records)
    print(f"Verified and extracted {len(records) - failed}/{len(records)} official PDFs; failed {failed}")
    if failed:
        raise SystemExit(1)


if __name__ == "__main__":
    main()

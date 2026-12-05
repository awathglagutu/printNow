"""Queue and process one local document: python test_phase1.py sample.jpg."""
import argparse
from pathlib import Path

import config
from converter import prepare_document
from db import enqueue_job, init_db, list_jobs
from worker import process_next_job


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("input_path")
    parser.add_argument("--copies", type=int, default=1)
    parser.add_argument("--color", choices=("color", "monochrome"), default="color")
    parser.add_argument("--page-range", default="all")
    parser.add_argument("--paper-size", default="A4")
    args = parser.parse_args()
    config.ensure_runtime_dirs()
    init_db()
    source = Path(args.input_path).resolve()
    normalized_path, page_count = prepare_document(str(source), config.STAGING_DIR)
    # Local CLI jobs are trusted, so they skip the public approval step.
    job_id = enqueue_job(source.name, str(source), normalized_path, page_count,
                         args.copies, args.page_range, args.color, args.paper_size,
                         customer_name="CLI", status="queued")["id"]
    process_next_job()
    row = next((job for job in list_jobs(100000) if job["id"] == job_id), None)
    print(row)
    return 0 if row and row["status"] == "done" else 1


if __name__ == "__main__":
    raise SystemExit(main())

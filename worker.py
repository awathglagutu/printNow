"""Polling print worker. The single-job function is also used by the CLI helper."""
import logging
import subprocess
import threading
import time
from pathlib import Path

import config
import db
from db import claim_next_job, mark_job_done, mark_job_failed

logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s")
logger = logging.getLogger(__name__)


def build_print_settings(job: dict) -> str:
    flags = []
    page_range = job.get("page_range", "all")
    if page_range and page_range.lower() != "all":
        flags.append(page_range)
    copies = int(job.get("copies", 1))
    if copies != 1:
        flags.append(f"{copies}x")
    flags.append("monochrome" if job.get("color_mode") == "monochrome" else "color")
    flags.append("fit")
    paper_size = job.get("paper_size", "A4")
    if paper_size:
        flags.append(f"paper={paper_size}")
    return ",".join(flags)


def build_command(job: dict) -> list[str]:
    printer_name = (job.get("printer_name") or "default").strip()
    target_args = ["-print-to-default"] if printer_name.lower() == "default" else ["-print-to", printer_name]
    return [config.SUMATRA_PATH, *target_args, "-silent", "-exit-when-done",
            "-print-settings", build_print_settings(job), job["normalized_pdf_path"]]


def process_job(job: dict) -> None:
    """Print a claimed job and persist its terminal status; never leak errors to loop."""
    job_id = int(job["id"])
    command = build_command(job)
    logger.info("SumatraPDF command: %s", subprocess.list2cmdline(command))
    try:
        if config.DRY_RUN:
            time.sleep(2)
        else:
            binary = Path(config.SUMATRA_PATH)
            if not binary.is_file():
                raise FileNotFoundError(f"SumatraPDF executable not found: {binary}")
            subprocess.run(command, check=True, timeout=120)
        mark_job_done(job_id)
    except Exception as exc:
        logger.exception("Print job %s failed", job_id)
        mark_job_failed(job_id, str(exc))


def process_one_job() -> bool:
    """Claim and process one job; return False when the queue is empty."""
    job = claim_next_job()
    if job is None:
        return False
    process_job(job)
    return True


def process_next_job() -> bool:
    """Backward-compatible alias retained for the Phase 1 CLI helper."""
    return process_one_job()


def cleanup_expired_files() -> None:
    """Purge expired canonical PDFs without touching paths outside staging/."""
    staging_dir = Path(config.STAGING_DIR).resolve()
    for job in db.get_expired_jobs(config.FILE_RETENTION_MINUTES):
        raw_path = job.get("normalized_pdf_path")
        if not raw_path:
            continue
        file_path = Path(raw_path).resolve()
        if file_path.parent != staging_dir or file_path.suffix.lower() != ".pdf":
            logger.warning("Skipping cleanup for job %s: file is outside staging", job["id"])
            continue
        try:
            if file_path.exists():
                if not file_path.is_file():
                    logger.warning("Skipping cleanup for job %s: path is not a file", job["id"])
                    continue
                file_path.unlink()
            db.clear_job_file_path(int(job["id"]))
            logger.info("Purged expired PDF for job %s: %s", job["id"], file_path)
        except OSError:
            logger.exception("Could not purge expired PDF for job %s", job["id"])


def run_worker_loop(stop_event: threading.Event | None = None) -> None:
    config.ensure_runtime_dirs()
    while stop_event is None or not stop_event.is_set():
        try:
            cleanup_expired_files()
            processed = process_one_job()
            # Retention 0 means a just-finished job should be purged this cycle.
            if processed and config.FILE_RETENTION_MINUTES <= 0:
                cleanup_expired_files()
            if not processed:
                if stop_event is None:
                    time.sleep(config.POLL_INTERVAL_SECONDS)
                elif stop_event.wait(config.POLL_INTERVAL_SECONDS):
                    break
        except Exception:
            # Database/transient errors should not terminate the service loop.
            logger.exception("Worker iteration failed")
            if stop_event is None:
                time.sleep(config.POLL_INTERVAL_SECONDS)
            elif stop_event.wait(config.POLL_INTERVAL_SECONDS):
                break


def run_worker() -> None:
    """Compatibility wrapper for standalone Phase 1 callers."""
    run_worker_loop()


if __name__ == "__main__":
    run_worker()

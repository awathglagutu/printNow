"""Polling print worker. The single-job function is also used by the CLI helper."""
import logging
import subprocess
import threading
import time
from pathlib import Path

import config
import db
import drafts
import duplex
import layout
import spooler
from db import claim_next_job, mark_job_done, mark_job_failed

logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s")
logger = logging.getLogger(__name__)

CALIBRATION_NAME = "Calibration test"


def is_duplex(job: dict) -> bool:
    return job.get("duplex") in ("long", "short")


def pages_per_sheet(job: dict) -> int:
    value = int(job.get("pages_per_sheet") or 1)
    return value if value in layout.PAGES_PER_SHEET else 1


def build_print_settings(job: dict, pass_pdf: bool = False, laid_out: bool = False) -> str:
    """SumatraPDF -print-settings.

    A two-pass PDF already holds the right pages and collated copies, so range
    and copies are left out for it. A laid-out (pages-per-sheet) PDF already has
    the range applied, so only copies are passed.
    """
    flags = []
    page_range = job.get("page_range", "all")
    if not pass_pdf and not laid_out and page_range and page_range.lower() != "all":
        flags.append(page_range)
    copies = int(job.get("copies", 1))
    if not pass_pdf and copies != 1:
        flags.append(f"{copies}x")
    flags.append("monochrome" if job.get("color_mode") == "monochrome" else "color")
    flags.append("fit")
    paper_size = job.get("paper_size", "A4")
    if paper_size:
        flags.append(f"paper={paper_size}")
    return ",".join(flags)


def build_command(job: dict, pdf_path: str | None = None, laid_out: bool = False) -> list[str]:
    """`pdf_path` is a two-pass file, or (with laid_out=True) a pages-per-sheet file."""
    printer_name = (job.get("printer_name") or "default").strip()
    target_args = ["-print-to-default"] if printer_name.lower() == "default" else ["-print-to", printer_name]
    pass_pdf = pdf_path is not None and not laid_out
    return [config.SUMATRA_PATH, *target_args, "-silent", "-exit-when-done",
            "-print-settings", build_print_settings(job, pass_pdf=pass_pdf, laid_out=laid_out),
            pdf_path or job["normalized_pdf_path"]]


def _build_layout_file(job: dict) -> Path:
    """Range + pages-per-sheet applied; used as the source for printing."""
    source = Path(job["normalized_pdf_path"])
    if not source.is_file():
        raise FileNotFoundError("The staged PDF is no longer available")
    target = source.with_name(f"{source.stem}.layout.tmp.pdf")
    layout.impose(str(source), str(target), page_range=job.get("page_range") or "all",
                  pages_per_sheet=pages_per_sheet(job), paper_size=job.get("paper_size") or "A4")
    return target


def _build_pass_file(job: dict, pass_number: int, laid_out: Path | None = None) -> Path:
    source = laid_out or Path(job["normalized_pdf_path"])
    if not source.is_file():
        raise FileNotFoundError("The staged PDF is no longer available")
    settings = db.get_settings()
    target = Path(job["normalized_pdf_path"]).with_name(
        f"{Path(job['normalized_pdf_path']).stem}.pass{pass_number}.tmp.pdf")
    duplex.build_pass_pdf(
        str(source), str(target), pass_number=pass_number,
        page_range="all" if laid_out else (job.get("page_range") or "all"),
        copies=int(job.get("copies") or 1),
        duplex=job.get("duplex") or "long",
        reverse_backs=settings["reverse_backs"] == "true",
        rotate_backs=settings["rotate_backs"] == "true",
    )
    return target


def process_job(job: dict) -> None:
    """Print one claimed pass and persist the next status; never leak errors to loop.

    Single-sided: printing -> final_check. Double-sided: pass 1 (fronts) ends in
    awaiting_flip; pass 2 (backs, status printing_back) ends in final_check.
    The owner then marks it checked (done).
    """
    job_id = int(job["id"])
    two_pass = is_duplex(job)
    pass_number = 2 if job.get("status") == db.STATUS_PRINTING_BACK else 1
    pass_file: Path | None = None
    layout_file: Path | None = None
    try:
        if pages_per_sheet(job) > 1:
            layout_file = _build_layout_file(job)
        if two_pass:
            pass_file = _build_pass_file(job, pass_number, layout_file)
            command = build_command(job, str(pass_file))
        elif layout_file is not None:
            command = build_command(job, str(layout_file), laid_out=True)
        else:
            command = build_command(job)
        logger.info("Job %s pass %s: %s", job_id, pass_number, subprocess.list2cmdline(command))
        if config.DRY_RUN:
            time.sleep(2)
        else:
            binary = Path(config.SUMATRA_PATH)
            if not binary.is_file():
                raise FileNotFoundError(f"SumatraPDF executable not found: {binary}")
            subprocess.run(command, check=True, timeout=300)
            if two_pass and pass_number == 1:
                # Sumatra returns once the fronts are spooled, not printed. Earlier
                # jobs in the batch may still be on the printer, so hold the flip
                # prompt until the queue is empty and the paper is out.
                spooler.wait_until_idle(job.get("printer_name"),
                                        timeout_seconds=config.FLIP_WAIT_TIMEOUT_SECONDS,
                                        settle_seconds=config.FLIP_SETTLE_SECONDS)
        if two_pass and pass_number == 1:
            db.mark_awaiting_flip(job_id)
        elif job.get("customer_name") == CALIBRATION_NAME:
            mark_job_done(job_id)  # a test sheet; nothing to check or deliver
        else:
            # The owner looks over the prints before the customer is told they're ready.
            db.mark_final_check(job_id)
    except Exception as exc:
        logger.exception("Print job %s failed", job_id)
        prefix = "Side 2 (backs): " if two_pass and pass_number == 2 else ""
        mark_job_failed(job_id, f"{prefix}{exc}")
    finally:
        for temp in (pass_file, layout_file):
            if temp is not None:
                temp.unlink(missing_ok=True)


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


def purge_staged_pdf(job: dict) -> bool:
    """Delete a job's staged PDF (only inside staging/) and clear its path.

    Returns True when the job no longer references a file on disk.
    """
    raw_path = job.get("normalized_pdf_path")
    if not raw_path:
        return True
    staging_dir = Path(config.STAGING_DIR).resolve()
    file_path = Path(raw_path).resolve()
    if file_path.parent != staging_dir or file_path.suffix.lower() != ".pdf":
        logger.warning("Skipping cleanup for job %s: file is outside staging", job["id"])
        return False
    try:
        if file_path.exists():
            if not file_path.is_file():
                logger.warning("Skipping cleanup for job %s: path is not a file", job["id"])
                return False
            file_path.unlink()
        db.clear_job_file_path(int(job["id"]))
        return True
    except OSError:
        logger.exception("Could not purge staged PDF for job %s", job["id"])
        return False


_last_draft_cleanup = 0.0


def cleanup_expired_files() -> None:
    """Purge expired PDFs of done/failed/rejected jobs; auto-reject stale pending requests.

    Pending requests keep their file until the owner acts, up to the
    PENDING_RETENTION_HOURS safety cap, after which they are rejected so the
    customer sees a clear outcome instead of waiting forever.
    """
    for job in db.get_expired_jobs(config.FILE_RETENTION_MINUTES, config.FAILED_FILE_RETENTION_HOURS * 60):
        if purge_staged_pdf(job):
            logger.info("Purged expired PDF for job %s", job["id"])
    global _last_draft_cleanup
    if time.monotonic() - _last_draft_cleanup > 60:
        _last_draft_cleanup = time.monotonic()
        drafts.cleanup()
    for job in db.get_stale_pending_jobs(config.PENDING_RETENTION_HOURS):
        rejected = db.reject_job(int(job["id"]), "Request expired before it was reviewed")
        if rejected is not None and purge_staged_pdf(rejected):
            logger.info("Auto-rejected stale pending request %s", job["id"])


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

"""FastAPI surface: public print-request portal + PIN-protected owner endpoints."""
from contextlib import asynccontextmanager
from collections import deque
import os
import re
import secrets
import subprocess
import tempfile
import threading
import time
import unicodedata
from pathlib import Path
from typing import Annotated, Optional

from fastapi import Body, Depends, FastAPI, File, Form, Header, HTTPException, Query, Request, UploadFile, status
from fastapi.responses import FileResponse
from fastapi.staticfiles import StaticFiles
from pydantic import BaseModel, Field

import config
import db
from converter import ALLOWED_EXTENSIONS, prepare_document
from worker import purge_staged_pdf, run_worker_loop


@asynccontextmanager
async def lifespan(app: FastAPI):
    config.ensure_runtime_dirs()
    Path("static").mkdir(parents=True, exist_ok=True)
    db.init_db()
    stop_event = None
    worker_thread = None
    if config.RUN_EMBEDDED_WORKER:
        stop_event = threading.Event()
        worker_thread = threading.Thread(
            target=run_worker_loop, args=(stop_event,), name="print-worker", daemon=True
        )
        worker_thread.start()
    try:
        yield
    finally:
        if stop_event is not None:
            stop_event.set()
        if worker_thread is not None:
            worker_thread.join(timeout=config.POLL_INTERVAL_SECONDS + 1)


app = FastAPI(title="PrintNow Request Portal", version="3.0", lifespan=lifespan)


# --------------------------------------------------------------------------- #
# Client identity and rate limiting
# --------------------------------------------------------------------------- #
def client_ip(request: Request) -> str:
    """Real client IP. Proxy headers are honoured only from a trusted local tunnel,
    so a direct caller cannot dodge rate limits by forging X-Forwarded-For."""
    peer = request.client.host if request.client else "unknown"
    if peer in config.TRUSTED_PROXIES:
        forwarded = (request.headers.get("cf-connecting-ip")
                     or request.headers.get("x-forwarded-for", "").split(",", 1)[0]).strip()
        if forwarded:
            return forwarded
    return peer


class SlidingWindowLimiter:
    """In-memory per-key sliding window. Good enough for a single-process server."""

    def __init__(self, limit: int, window_seconds: float):
        self.limit = limit
        self.window = window_seconds
        self._hits: dict[str, deque[float]] = {}
        self._lock = threading.Lock()

    def _prune(self, now: float) -> None:
        for key, hits in list(self._hits.items()):
            while hits and now - hits[0] >= self.window:
                hits.popleft()
            if not hits:
                self._hits.pop(key, None)

    def retry_after(self, key: str) -> Optional[int]:
        """Seconds until `key` may try again, or None if it is under the limit."""
        now = time.monotonic()
        with self._lock:
            self._prune(now)
            hits = self._hits.get(key)
            if hits and len(hits) >= self.limit:
                return max(1, int(self.window - (now - hits[0])))
            return None

    def hit(self, key: str) -> None:
        with self._lock:
            self._hits.setdefault(key, deque()).append(time.monotonic())

    def reset(self, key: str) -> None:
        with self._lock:
            self._hits.pop(key, None)


_pin_failures = SlidingWindowLimiter(limit=5, window_seconds=5 * 60)
_request_limiter = SlidingWindowLimiter(config.REQUEST_RATE_LIMIT, config.REQUEST_RATE_WINDOW_SECONDS)
_lookup_limiter = SlidingWindowLimiter(limit=120, window_seconds=60)


def _raise_rate_limited(retry_after: int, detail: str) -> None:
    raise HTTPException(status_code=status.HTTP_429_TOO_MANY_REQUESTS, detail=detail,
                        headers={"Retry-After": str(retry_after)})


def verify_pin(request: Request, x_print_pin: str | None = Header(default=None)) -> None:
    ip = client_ip(request)
    wait = _pin_failures.retry_after(ip)
    if wait is not None:
        _raise_rate_limited(wait, "Too many PIN attempts; try again after the window resets")
    if x_print_pin is None or not secrets.compare_digest(x_print_pin, config.PRINT_PIN):
        _pin_failures.hit(ip)
        raise HTTPException(status_code=status.HTTP_401_UNAUTHORIZED, detail="Invalid or missing print PIN")
    _pin_failures.reset(ip)


PinAuth = Annotated[None, Depends(verify_pin)]


# --------------------------------------------------------------------------- #
# Validation helpers
# --------------------------------------------------------------------------- #
_PAGE_RANGE_RE = re.compile(r"^\d+(-\d+)?(,\d+(-\d+)?)*$")
_COLOR_ALIASES = {"color": "color", "colour": "color", "monochrome": "monochrome",
                  "grayscale": "monochrome", "greyscale": "monochrome", "bw": "monochrome"}
_PAPER_ALIASES = {"a4": "A4", "letter": "Letter"}


def _clean_text(value: str) -> str:
    """Drop control characters and collapse whitespace."""
    value = "".join(" " if unicodedata.category(ch)[0] == "C" else ch for ch in (value or ""))
    return re.sub(r"\s+", " ", value).strip()


def _validate_options(copies: int, color_mode: str, paper_size: str, page_range: str) -> tuple[str, str, str]:
    if not 1 <= copies <= config.MAX_COPIES:
        raise HTTPException(status_code=400, detail=f"copies must be between 1 and {config.MAX_COPIES}")
    color = _COLOR_ALIASES.get((color_mode or "").strip().lower())
    if color is None:
        raise HTTPException(status_code=400, detail="color_mode must be 'color' or 'monochrome'")
    paper = _PAPER_ALIASES.get((paper_size or "").strip().lower())
    if paper is None:
        raise HTTPException(status_code=400, detail="paper_size must be 'A4' or 'Letter'")
    return color, paper, _normalize_page_range(page_range)


def _normalize_page_range(raw: str) -> str:
    """Strictly validate the range. It is passed to SumatraPDF's comma-separated
    -print-settings, so unvalidated input like '1,99x' would inject extra copies."""
    value = re.sub(r"\s+", "", raw or "").lower()
    if value in {"", "all"}:
        return "all"
    if not _PAGE_RANGE_RE.match(value) or len(value) > 100:
        raise HTTPException(status_code=400, detail="page_range must be 'all' or like '1-3,5'")
    for part in value.split(","):
        start, _, end = part.partition("-")
        if int(start) < 1 or (end and int(end) < int(start)):
            raise HTTPException(status_code=400, detail=f"Invalid page range segment: {part}")
    return value


def _check_range_within(page_range: str, page_count: int) -> None:
    if page_range == "all":
        return
    for part in page_range.split(","):
        start, _, end = part.partition("-")
        if int(end or start) > page_count:
            raise HTTPException(status_code=400,
                                detail=f"page_range goes past the last page (document has {page_count})")


def _installed_printers() -> list[str]:
    result = subprocess.run(
        ["powershell", "-NoProfile", "-Command", "Get-Printer | Select-Object -ExpandProperty Name"],
        capture_output=True, text=True, check=True, timeout=15,
    )
    return [line.strip() for line in result.stdout.splitlines() if line.strip()]


def _resolve_printer(printer_name: Optional[str]) -> str:
    name = (printer_name or "").strip() or "default"
    if name.lower() == "default":
        return "default"
    try:
        printers = _installed_printers()
    except (OSError, subprocess.SubprocessError) as exc:
        raise HTTPException(status_code=500, detail=f"Could not validate printer: {exc}") from exc
    canonical = {item.casefold(): item for item in printers}
    if name.casefold() not in canonical:
        raise HTTPException(status_code=400, detail="printer_name must match an installed printer")
    return canonical[name.casefold()]


def _add_file_availability(job: dict) -> dict:
    result = dict(job)
    path = result.get("normalized_pdf_path")
    result["file_available"] = bool(path and os.path.exists(path))
    return result


async def _stage_upload(file: UploadFile, paper_size: str) -> tuple[Path, int, str]:
    """Stream an upload to disk with a size cap and normalize it to a PDF."""
    original_filename = Path(file.filename or "upload").name[:200] or "upload"
    suffix = Path(original_filename).suffix.lower()
    if suffix not in ALLOWED_EXTENSIONS:
        raise HTTPException(status_code=400, detail="Only PDF, JPG and PNG files are accepted")
    config.ensure_runtime_dirs()
    temp_path: Path | None = None
    max_bytes = config.MAX_UPLOAD_MB * 1024 * 1024
    try:
        with tempfile.NamedTemporaryFile(prefix="upload-", suffix=suffix,
                                         dir=config.STAGING_DIR, delete=False) as temp:
            temp_path = Path(temp.name)
            total = 0
            while chunk := await file.read(1024 * 1024):
                total += len(chunk)
                if total > max_bytes:
                    raise HTTPException(status_code=413, detail=f"Upload exceeds {config.MAX_UPLOAD_MB} MB")
                temp.write(chunk)
        if total == 0:
            raise HTTPException(status_code=400, detail="Uploaded file is empty")
        try:
            normalized, page_count = prepare_document(str(temp_path), config.STAGING_DIR, paper_size=paper_size)
        except ValueError as exc:
            raise HTTPException(status_code=400, detail=str(exc)) from exc
        return Path(normalized), page_count, original_filename
    finally:
        await file.close()
        if temp_path is not None:
            temp_path.unlink(missing_ok=True)


def _get_job_or_404(job_id: int) -> dict:
    job = db.get_job(job_id)
    if job is None:
        raise HTTPException(status_code=404, detail="Job not found")
    return job


# --------------------------------------------------------------------------- #
# Public routes (no PIN)
# --------------------------------------------------------------------------- #
@app.get("/api/health")
def health() -> dict:
    return {"status": "ok", "dry_run": config.DRY_RUN, "version": app.version}


@app.post("/api/requests", status_code=status.HTTP_201_CREATED)
async def create_request(
    request: Request,
    file: Annotated[UploadFile, File()],
    customer_name: Annotated[str, Form()],
    customer_note: Annotated[str, Form()] = "",
    copies: Annotated[int, Form()] = 1,
    page_range: Annotated[str, Form()] = "all",
    color_mode: Annotated[str, Form()] = "color",
    paper_size: Annotated[str, Form()] = "A4",
) -> dict:
    ip = client_ip(request)
    wait = _request_limiter.retry_after(ip)
    if wait is not None:
        _raise_rate_limited(wait, "Too many print requests from this device. Please try again later.")
    _request_limiter.hit(ip)

    name = _clean_text(customer_name)
    note = _clean_text(customer_note)
    if not 1 <= len(name) <= 60:
        raise HTTPException(status_code=400, detail="customer_name must be 1-60 characters")
    if len(note) > 200:
        raise HTTPException(status_code=400, detail="customer_note must be at most 200 characters")
    color, paper, page_range = _validate_options(copies, color_mode, paper_size, page_range)
    if db.count_pending() >= config.MAX_PENDING_JOBS:
        raise HTTPException(status_code=503, detail="The print shop is busy. Please try again later.")

    normalized_path, page_count, original_filename = await _stage_upload(file, paper)
    try:
        _check_range_within(page_range, page_count)
        created = db.enqueue_job(original_filename, str(normalized_path), str(normalized_path),
                                 page_count, copies, page_range, color, paper, "default",
                                 customer_name=name, customer_note=note, status=db.STATUS_PENDING)
    except BaseException:
        normalized_path.unlink(missing_ok=True)
        raise
    public = db.get_job_by_tracking_code(created["tracking_code"]) or {}
    return {
        "tracking_code": created["tracking_code"],
        "status": db.STATUS_PENDING,
        "customer_name": name,
        "original_filename": original_filename,
        "page_count": page_count,
        "copies": copies,
        "color_mode": color,
        "paper_size": paper,
        "page_range": page_range,
        "created_at": public.get("created_at"),
    }


@app.get("/api/requests/{tracking_code}")
def get_request(tracking_code: str, request: Request) -> dict:
    ip = client_ip(request)
    wait = _lookup_limiter.retry_after(ip)
    if wait is not None:
        _raise_rate_limited(wait, "Too many lookups. Please slow down.")
    _lookup_limiter.hit(ip)
    job = db.get_job_by_tracking_code(tracking_code)
    if job is None:
        raise HTTPException(status_code=404, detail="No request found for that tracking code")
    return job


@app.delete("/api/requests/{tracking_code}")
def cancel_request(tracking_code: str, request: Request) -> dict:
    """Let a customer withdraw their own request while it is still awaiting approval."""
    ip = client_ip(request)
    wait = _lookup_limiter.retry_after(ip)
    if wait is not None:
        _raise_rate_limited(wait, "Too many lookups. Please slow down.")
    _lookup_limiter.hit(ip)
    job_id = db.get_job_id_by_tracking_code(tracking_code)
    if job_id is None:
        raise HTTPException(status_code=404, detail="No request found for that tracking code")
    rejected = db.reject_job(job_id, "Cancelled by customer")
    if rejected is None:
        raise HTTPException(status_code=409, detail="Only requests awaiting approval can be cancelled")
    purge_staged_pdf(rejected)
    return db.get_job_by_tracking_code(tracking_code) or {}


# --------------------------------------------------------------------------- #
# Owner routes (X-Print-Pin)
# --------------------------------------------------------------------------- #
class ApproveBody(BaseModel):
    printer_name: Optional[str] = Field(default=None, max_length=200)


class RejectBody(BaseModel):
    reason: str = Field(default="", max_length=200)


@app.post("/api/auth/verify", dependencies=[Depends(verify_pin)])
def auth_verify() -> dict:
    return {"authenticated": True}


@app.get("/api/printers", dependencies=[Depends(verify_pin)])
def get_printers() -> dict:
    try:
        return {"printers": _installed_printers()}
    except (OSError, subprocess.SubprocessError) as exc:
        raise HTTPException(status_code=500, detail=f"Could not list installed printers: {exc}") from exc


@app.post("/api/jobs", status_code=status.HTTP_201_CREATED)
async def create_job(
    _: PinAuth,
    file: Annotated[UploadFile, File()],
    copies: Annotated[int, Form()] = 1,
    page_range: Annotated[str, Form()] = "all",
    color_mode: Annotated[str, Form()] = "color",
    paper_size: Annotated[str, Form()] = "A4",
    printer_name: Annotated[str, Form()] = "default",
) -> dict:
    """Owner's own direct print: skips approval and goes straight to the queue."""
    color, paper, page_range = _validate_options(copies, color_mode, paper_size, page_range)
    printer = _resolve_printer(printer_name)
    normalized_path, page_count, original_filename = await _stage_upload(file, paper)
    try:
        _check_range_within(page_range, page_count)
        created = db.enqueue_job(original_filename, str(normalized_path), str(normalized_path),
                                 page_count, copies, page_range, color, paper, printer,
                                 customer_name="Owner", status=db.STATUS_QUEUED)
    except BaseException:
        normalized_path.unlink(missing_ok=True)
        raise
    return _add_file_availability(db.get_job(created["id"]) or {})


@app.get("/api/jobs", dependencies=[Depends(verify_pin)])
def get_jobs(limit: int = Query(default=50, ge=0, le=500)) -> dict:
    """All pending requests plus the `limit` most recent other jobs."""
    counts = db.count_by_status()
    return {
        "jobs": [_add_file_availability(job) for job in db.list_jobs(limit)],
        "counts": counts,
        "pending_count": counts.get(db.STATUS_PENDING, 0),
    }


@app.get("/api/jobs/{job_id}", dependencies=[Depends(verify_pin)])
def get_job(job_id: int) -> dict:
    return _add_file_availability(_get_job_or_404(job_id))


@app.get("/api/jobs/{job_id}/preview", dependencies=[Depends(verify_pin)])
def preview_job(job_id: int) -> FileResponse:
    job = _get_job_or_404(job_id)
    path = job.get("normalized_pdf_path")
    staging_dir = Path(config.STAGING_DIR).resolve()
    if not path or not Path(path).is_file() or Path(path).resolve().parent != staging_dir:
        raise HTTPException(status_code=410, detail="The staged PDF is no longer available")
    download_name = f"{Path(job.get('original_filename') or 'document').stem}.pdf"
    return FileResponse(path, media_type="application/pdf", filename=download_name,
                        content_disposition_type="inline",
                        headers={"Cache-Control": "no-store", "X-Content-Type-Options": "nosniff"})


@app.post("/api/jobs/{job_id}/approve", dependencies=[Depends(verify_pin)])
def approve_job(job_id: int, body: Annotated[Optional[ApproveBody], Body()] = None) -> dict:
    job = _get_job_or_404(job_id)
    if job["status"] != db.STATUS_PENDING:
        raise HTTPException(status_code=409, detail=f"Only pending requests can be approved (status: {job['status']})")
    path = job.get("normalized_pdf_path")
    if not path or not Path(path).is_file():
        raise HTTPException(status_code=409, detail="The staged PDF is missing; this request cannot be printed")
    printer = _resolve_printer(body.printer_name) if body and body.printer_name else None
    updated = db.approve_job(job_id, printer)
    if updated is None:  # lost a race with another approve/reject
        raise HTTPException(status_code=409, detail="This request was already handled")
    return _add_file_availability(updated)


@app.post("/api/jobs/{job_id}/reject", dependencies=[Depends(verify_pin)])
def reject_job(job_id: int, body: Annotated[Optional[RejectBody], Body()] = None) -> dict:
    job = _get_job_or_404(job_id)
    if job["status"] != db.STATUS_PENDING:
        raise HTTPException(status_code=409, detail=f"Only pending requests can be rejected (status: {job['status']})")
    reason = _clean_text(body.reason if body else "")
    updated = db.reject_job(job_id, reason)
    if updated is None:
        raise HTTPException(status_code=409, detail="This request was already handled")
    purge_staged_pdf(updated)  # free disk space right away
    return _add_file_availability(db.get_job(job_id) or updated)


@app.post("/api/jobs/{job_id}/retry", dependencies=[Depends(verify_pin)])
def retry_job(job_id: int) -> dict:
    job = _get_job_or_404(job_id)
    if job["status"] in (db.STATUS_PRINTING, db.STATUS_PENDING, db.STATUS_REJECTED):
        raise HTTPException(status_code=409, detail=f"A {job['status']} job cannot be retried")
    normalized_path = job.get("normalized_pdf_path")
    if not normalized_path or not Path(normalized_path).is_file():
        raise HTTPException(status_code=409, detail="Normalized PDF is no longer available")
    updated = db.retry_job(job_id)
    if updated is None:
        raise HTTPException(status_code=409, detail="This job cannot be retried right now")
    return _add_file_availability(updated)


@app.delete("/api/jobs/{job_id}")
def remove_job(job_id: int, _: PinAuth) -> dict:
    job = _get_job_or_404(job_id)
    if job["status"] == db.STATUS_PRINTING:
        raise HTTPException(status_code=409, detail="A printing job cannot be deleted")
    deleted = db.delete_job(job_id)
    if deleted is None:
        raise HTTPException(status_code=404, detail="Job not found")
    staged_dir = Path(config.STAGING_DIR).resolve()
    normalized_path = deleted.get("normalized_pdf_path")
    if normalized_path:
        normalized = Path(normalized_path).resolve()
        if normalized.parent == staged_dir:
            normalized.unlink(missing_ok=True)
    return {"deleted": True, "id": job_id}


# --------------------------------------------------------------------------- #
# Pages. Keep the static mount last so /api/... always reaches FastAPI.
# --------------------------------------------------------------------------- #
@app.get("/admin", include_in_schema=False)
@app.get("/admin/", include_in_schema=False)
def admin_page() -> FileResponse:
    return FileResponse("static/admin.html", headers={"Cache-Control": "no-cache"})


Path("static").mkdir(parents=True, exist_ok=True)
app.mount("/", StaticFiles(directory="static", html=True), name="static")


if __name__ == "__main__":
    import uvicorn

    uvicorn.run("main:app", host=config.API_HOST, port=config.API_PORT, reload=False)

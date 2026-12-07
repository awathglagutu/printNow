"""FastAPI surface: public print-request portal + PIN-protected owner endpoints."""
from contextlib import asynccontextmanager
from collections import deque
import json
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
from fastapi.responses import FileResponse, Response
from fastapi.staticfiles import StaticFiles
from pydantic import BaseModel, Field

import config
import db
import drafts
import duplex
import layout
import pricing
from converter import ALLOWED_EXTENSIONS, prepare_document
from worker import purge_staged_pdf, run_worker_loop


@asynccontextmanager
async def lifespan(app: FastAPI):
    config.ensure_runtime_dirs()
    db.init_db()
    stop_event = None
    worker_thread = None
    if config.RUN_EMBEDDED_WORKER:
        db.recover_interrupted_jobs()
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


# Bump API_VERSION when the pages or the owner app need new server behaviour, so
# they can tell the owner to restart an old server instead of failing oddly.
# 4 = multi-file requests, drafts, pricing.
# 5 = customer room/block, final_check status, PDF download.
API_VERSION = 5
app = FastAPI(title="PrintNow Request Portal", version=f"{API_VERSION}.0", lifespan=lifespan)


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
_draft_limiter = SlidingWindowLimiter(limit=20, window_seconds=10 * 60)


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
_DUPLEX_ALIASES = {"simplex": "simplex", "single": "simplex", "one": "simplex",
                   "long": "long", "double": "long", "duplex": "long", "short": "short"}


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


def _normalize_pages_per_sheet(value) -> int:
    try:
        number = int(value)
    except (TypeError, ValueError):
        number = 0
    if number not in layout.PAGES_PER_SHEET:
        raise HTTPException(status_code=400, detail="pages_per_sheet must be 1, 2 or 4")
    return number


def _normalize_duplex(value: str) -> str:
    mode = _DUPLEX_ALIASES.get((value or "simplex").strip().lower())
    if mode is None:
        raise HTTPException(status_code=400, detail="duplex must be 'simplex', 'long' or 'short'")
    return mode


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


def _sheets(job: dict) -> int:
    return duplex.sheet_count(int(job.get("page_count") or 0), job.get("page_range") or "all",
                              int(job.get("copies") or 1), job.get("duplex") or "simplex",
                              int(job.get("pages_per_sheet") or 1))


def _add_file_availability(job: dict) -> dict:
    """Owner view of a job: every column plus file_available, sheets and adjustments."""
    result = dict(job)
    path = result.get("normalized_pdf_path")
    result["file_available"] = bool(path and os.path.exists(path))
    result["sheets"] = _sheets(result)
    result["price_cents"] = pricing.job_price(result)
    result["adjustments"] = db.adjustments(result)
    return result


_IN_PROGRESS = (db.STATUS_PRINTING, db.STATUS_AWAITING_FLIP, db.STATUS_BACKS_QUEUED, db.STATUS_PRINTING_BACK)


def batch_status(statuses: list[str]) -> str:
    """One status for a whole request, used by the customer's progress tracker."""
    found = set(statuses)
    if not found or found == {db.STATUS_REJECTED}:
        return db.STATUS_REJECTED
    if db.STATUS_PENDING in found:
        return db.STATUS_PENDING
    if found & set(_IN_PROGRESS):
        return db.STATUS_PRINTING
    if db.STATUS_QUEUED in found:
        return db.STATUS_QUEUED
    if db.STATUS_FAILED in found:
        return db.STATUS_FAILED
    if db.STATUS_FINAL_CHECK in found:
        return db.STATUS_FINAL_CHECK
    return db.STATUS_DONE


def _batch_view(jobs: list[dict]) -> dict:
    """Customer-safe view of a request with all its files and the price."""
    items = []
    for job in jobs:
        item = db.public_job(job)
        item["sheets"] = _sheets(job)
        item["price_cents"] = pricing.job_price(job)
        items.append(item)
    charged = [i for i in items if i["status"] != db.STATUS_REJECTED]
    first = jobs[0]
    return {
        "tracking_code": first.get("batch_code") or first.get("tracking_code"),
        "customer_name": first.get("customer_name"),
        "customer_room": first.get("customer_room") or "",
        "status": batch_status([i["status"] for i in items]),
        "created_at": first.get("created_at"),
        "file_count": len(items),
        "total_sheets": sum(i["sheets"] for i in charged),
        "total_cents": sum(i["price_cents"] for i in charged) + pricing.COD_FEE,
        "cod_cents": pricing.COD_FEE,
        "items": items,
    }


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
    return {"status": "ok", "dry_run": config.DRY_RUN, "version": app.version, "api_version": API_VERSION}


def _parse_items(raw: Optional[str], file_count: int) -> list[dict]:
    try:
        items = json.loads(raw or "[]")
    except ValueError as exc:
        raise HTTPException(status_code=400, detail="items must be a JSON list") from exc
    if not isinstance(items, list) or not items:
        raise HTTPException(status_code=400, detail="Add at least one file")
    if len(items) > config.MAX_FILES_PER_REQUEST:
        raise HTTPException(status_code=400, detail=f"You can send at most {config.MAX_FILES_PER_REQUEST} files at once")
    used: set[int] = set()
    for number, item in enumerate(items, start=1):
        if not isinstance(item, dict):
            raise HTTPException(status_code=400, detail=f"File {number}: invalid settings")
        if item.get("draft_id"):
            continue
        index = item.get("file_index")
        if not isinstance(index, int) or not 0 <= index < file_count or index in used:
            raise HTTPException(status_code=400, detail=f"File {number}: missing upload")
        used.add(index)
    return items


@app.post("/api/requests", status_code=status.HTTP_201_CREATED)
async def create_request(
    request: Request,
    customer_name: Annotated[str, Form()],
    customer_note: Annotated[str, Form()] = "",
    customer_room: Annotated[str, Form()] = "",
    items: Annotated[Optional[str], Form()] = None,
    files: Annotated[Optional[list[UploadFile]], File()] = None,
    # Single-file form (older pages and scripts); used when `items` is absent.
    file: Annotated[Optional[UploadFile], File()] = None,
    copies: Annotated[int, Form()] = 1,
    page_range: Annotated[str, Form()] = "all",
    color_mode: Annotated[str, Form()] = "color",
    paper_size: Annotated[str, Form()] = "A4",
    duplex: Annotated[str, Form()] = "simplex",
    pages_per_sheet: Annotated[int, Form()] = 1,
) -> dict:
    """Create a request of 1-5 files, each with its own print settings.

    `items` is a JSON list; each entry has copies, page_range, color_mode,
    paper_size, duplex, pages_per_sheet and either file_index (into `files`)
    or draft_id (a Word file already converted with POST /api/drafts).
    """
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
    room = _clean_text(customer_room)
    if not room:
        raise HTTPException(status_code=400, detail="Please enter your room number and block")
    if len(room) > 40:
        raise HTTPException(status_code=400, detail="Room and block must be at most 40 characters")

    uploads = list(files or [])
    if items is None:
        if file is None:
            raise HTTPException(status_code=400, detail="Add at least one file")
        uploads = [file]
        items = json.dumps([{"file_index": 0, "copies": copies, "page_range": page_range,
                             "color_mode": color_mode, "paper_size": paper_size,
                             "duplex": duplex, "pages_per_sheet": pages_per_sheet}])
    entries = _parse_items(items, len(uploads))

    duplex_enabled = db.get_settings()["duplex_enabled"] == "true"
    plans = []
    for number, entry in enumerate(entries, start=1):
        try:
            item_copies = int(entry.get("copies", 1))
            color, paper, item_range = _validate_options(
                item_copies, str(entry.get("color_mode", "color")),
                str(entry.get("paper_size", "A4")), str(entry.get("page_range", "all")))
            sides = _normalize_duplex(str(entry.get("duplex", "simplex")))
            per_sheet = _normalize_pages_per_sheet(entry.get("pages_per_sheet", 1))
        except (TypeError, ValueError) as exc:
            raise HTTPException(status_code=400, detail=f"File {number}: invalid settings") from exc
        except HTTPException as exc:
            raise HTTPException(status_code=exc.status_code, detail=f"File {number}: {exc.detail}") from exc
        if sides != "simplex" and not duplex_enabled:
            raise HTTPException(status_code=400, detail=f"File {number}: double-sided printing is not available right now")
        draft_id = entry.get("draft_id")
        if draft_id and drafts.get(str(draft_id)) is None:
            raise HTTPException(status_code=400, detail=f"File {number}: this file expired, please add it again")
        plans.append({"copies": item_copies, "color": color, "paper": paper, "range": item_range,
                      "duplex": sides, "per_sheet": per_sheet, "draft_id": draft_id,
                      "file_index": entry.get("file_index")})
    if db.count_pending() + len(plans) > config.MAX_PENDING_JOBS:
        raise HTTPException(status_code=503, detail="The print shop is busy. Please try again later.")

    staged: list[Path] = []
    try:
        # Uploads first (they can still fail), drafts last (taking one consumes it).
        for number, plan in enumerate(plans, start=1):
            if plan["draft_id"]:
                continue
            try:
                path, count, filename = await _stage_upload(uploads[plan["file_index"]], plan["paper"])
            except HTTPException as exc:
                raise HTTPException(status_code=exc.status_code, detail=f"File {number}: {exc.detail}") from exc
            staged.append(path)
            plan.update(path=path, page_count=count, filename=filename)
        for number, plan in enumerate(plans, start=1):
            if not plan["draft_id"]:
                continue
            taken = drafts.take(str(plan["draft_id"]))
            if taken is None:
                raise HTTPException(status_code=400, detail=f"File {number}: this file expired, please add it again")
            staged.append(taken[0])
            plan.update(path=taken[0], page_count=taken[1], filename=taken[2])
        for number, plan in enumerate(plans, start=1):
            try:
                _check_range_within(plan["range"], plan["page_count"])
            except HTTPException as exc:
                raise HTTPException(status_code=400, detail=f"File {number} ({plan['filename']}): {exc.detail}") from exc

        batch_code: Optional[str] = None
        for number, plan in enumerate(plans, start=1):
            created = db.enqueue_job(
                plan["filename"], str(plan["path"]), str(plan["path"]), plan["page_count"],
                plan["copies"], plan["range"], plan["color"], plan["paper"], "default",
                customer_name=name, customer_note=note, customer_room=room, status=db.STATUS_PENDING,
                duplex=plan["duplex"], pages_per_sheet=plan["per_sheet"],
                batch_code=batch_code, batch_index=number, batch_size=len(plans))
            batch_code = created["batch_code"]
    except BaseException:
        for path in staged:
            path.unlink(missing_ok=True)
        raise
    return _batch_view(db.get_batch_jobs(batch_code or ""))


@app.post("/api/drafts", status_code=status.HTTP_201_CREATED)
async def create_draft(request: Request, file: Annotated[UploadFile, File()]) -> dict:
    """Convert a Word file now so the customer can preview and price it before sending."""
    ip = client_ip(request)
    wait = _draft_limiter.retry_after(ip)
    if wait is not None:
        _raise_rate_limited(wait, "Too many files converted from this device. Please try again later.")
    _draft_limiter.hit(ip)
    path, page_count, filename = await _stage_upload(file, "A4")
    try:
        token = drafts.create(path, filename, page_count)
    except BaseException:
        path.unlink(missing_ok=True)
        raise
    return {"draft_id": token, "page_count": page_count, "original_filename": filename}


@app.get("/api/drafts/{draft_id}")
def get_draft(draft_id: str, request: Request) -> FileResponse:
    ip = client_ip(request)
    wait = _lookup_limiter.retry_after(ip)
    if wait is not None:
        _raise_rate_limited(wait, "Too many lookups. Please slow down.")
    _lookup_limiter.hit(ip)
    draft = drafts.get(draft_id)
    if draft is None:
        raise HTTPException(status_code=404, detail="This converted file has expired")
    return FileResponse(draft["path"], media_type="application/pdf",
                        headers={"Cache-Control": "no-store", "X-Content-Type-Options": "nosniff"})


@app.get("/api/requests/{tracking_code}")
def get_request(tracking_code: str, request: Request) -> dict:
    ip = client_ip(request)
    wait = _lookup_limiter.retry_after(ip)
    if wait is not None:
        _raise_rate_limited(wait, "Too many lookups. Please slow down.")
    _lookup_limiter.hit(ip)
    jobs = db.get_batch_jobs(tracking_code)
    if not jobs:
        raise HTTPException(status_code=404, detail="No request found for that tracking code")
    return _batch_view(jobs)


@app.delete("/api/requests/{tracking_code}")
def cancel_request(tracking_code: str, request: Request) -> dict:
    """Let a customer withdraw their own request while it is still awaiting approval."""
    ip = client_ip(request)
    wait = _lookup_limiter.retry_after(ip)
    if wait is not None:
        _raise_rate_limited(wait, "Too many lookups. Please slow down.")
    _lookup_limiter.hit(ip)
    jobs = db.get_batch_jobs(tracking_code)
    if not jobs:
        raise HTTPException(status_code=404, detail="No request found for that tracking code")
    cancelled = 0
    for job in jobs:
        rejected = db.reject_job(int(job["id"]), "Cancelled by customer")
        if rejected is not None:
            purge_staged_pdf(rejected)
            cancelled += 1
    if not cancelled:
        raise HTTPException(status_code=409, detail="Only requests awaiting approval can be cancelled")
    return _batch_view(db.get_batch_jobs(tracking_code))


@app.get("/api/theme")
def theme(response: Response) -> dict:
    """Light or dark look for the customer page (switched from the controller)."""
    response.headers["Cache-Control"] = "no-store"
    return {"theme": config.ui_theme()}


@app.get("/api/settings/public")
def public_settings() -> dict:
    """What the customer page needs to know (no calibration details)."""
    return {
        "api_version": API_VERSION,
        "duplex_enabled": db.get_settings()["duplex_enabled"] == "true",
        "max_files": config.MAX_FILES_PER_REQUEST,
        "pricing": pricing.public_rates(),
        "theme": config.ui_theme(),
    }


# --------------------------------------------------------------------------- #
# Owner routes (X-Print-Pin)
# --------------------------------------------------------------------------- #
class ApproveBody(BaseModel):
    printer_name: Optional[str] = Field(default=None, max_length=200)


class RejectBody(BaseModel):
    reason: str = Field(default="", max_length=200)


class EditBody(BaseModel):
    """Owner changes to a pending request; omitted fields stay as they are."""
    copies: Optional[int] = None
    page_range: Optional[str] = Field(default=None, max_length=100)
    color_mode: Optional[str] = None
    paper_size: Optional[str] = None
    duplex: Optional[str] = None
    pages_per_sheet: Optional[int] = None
    printer_name: Optional[str] = Field(default=None, max_length=200)
    owner_message: Optional[str] = Field(default=None, max_length=200)


class SettingsBody(BaseModel):
    duplex_enabled: Optional[bool] = None
    reverse_backs: Optional[bool] = None
    rotate_backs: Optional[bool] = None
    reload_hint: Optional[str] = Field(default=None, max_length=120)
    mark_calibrated: bool = False


class CalibrationBody(BaseModel):
    printer_name: Optional[str] = Field(default=None, max_length=200)
    paper_size: str = "A4"


def _settings_view() -> dict:
    s = db.get_settings()
    return {
        "duplex_enabled": s["duplex_enabled"] == "true",
        "reverse_backs": s["reverse_backs"] == "true",
        "rotate_backs": s["rotate_backs"] == "true",
        "reload_hint": s["reload_hint"],
        "calibrated_at": s["calibrated_at"] or None,
    }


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
    duplex: Annotated[str, Form()] = "simplex",
    pages_per_sheet: Annotated[int, Form()] = 1,
) -> dict:
    """Owner's own direct print: skips approval and goes straight to the queue."""
    color, paper, page_range = _validate_options(copies, color_mode, paper_size, page_range)
    sides = _normalize_duplex(duplex)
    per_sheet = _normalize_pages_per_sheet(pages_per_sheet)
    printer = _resolve_printer(printer_name)
    normalized_path, page_count, original_filename = await _stage_upload(file, paper)
    try:
        _check_range_within(page_range, page_count)
        created = db.enqueue_job(original_filename, str(normalized_path), str(normalized_path),
                                 page_count, copies, page_range, color, paper, printer,
                                 customer_name="Owner", status=db.STATUS_QUEUED, duplex=sides,
                                 pages_per_sheet=per_sheet)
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
        "settings": _settings_view(),
        "pricing": pricing.public_rates(),
    }


@app.get("/api/history", dependencies=[Depends(verify_pin)])
def get_history(
    filter: str = Query(default="done", pattern="^(done|issues)$"),
    page: int = Query(default=1, ge=1),
    page_size: int = Query(default=10, ge=1, le=50),
) -> dict:
    """Finished jobs one page at a time: `done`, or `issues` (failed + rejected)."""
    statuses = db.HISTORY_FILTERS[filter]
    _, total = db.list_history(statuses, 0, 0)
    pages = max(1, -(-total // page_size))
    page = min(page, pages)  # e.g. the last item of the last page was deleted
    jobs, total = db.list_history(statuses, (page - 1) * page_size, page_size)
    return {"jobs": [_add_file_availability(j) for j in jobs], "total": total,
            "page": page, "pages": pages, "page_size": page_size}


@app.patch("/api/jobs/{job_id}", dependencies=[Depends(verify_pin)])
def edit_job(job_id: int, body: EditBody) -> dict:
    """Change a pending request's print settings before approving it.

    The customer's original choices stay in requested_* and show up as
    `adjustments` on both the owner and the customer side.
    """
    job = _get_job_or_404(job_id)
    if job["status"] != db.STATUS_PENDING:
        raise HTTPException(status_code=409, detail="Only requests awaiting approval can be edited")
    color, paper, page_range = _validate_options(
        body.copies if body.copies is not None else int(job["copies"] or 1),
        body.color_mode if body.color_mode is not None else job["color_mode"],
        body.paper_size if body.paper_size is not None else job["paper_size"],
        body.page_range if body.page_range is not None else job["page_range"],
    )
    _check_range_within(page_range, int(job["page_count"] or 0))
    changes = {
        "copies": body.copies if body.copies is not None else int(job["copies"] or 1),
        "color_mode": color, "paper_size": paper, "page_range": page_range,
        "duplex": _normalize_duplex(body.duplex if body.duplex is not None else (job.get("duplex") or "simplex")),
        "pages_per_sheet": _normalize_pages_per_sheet(
            body.pages_per_sheet if body.pages_per_sheet is not None else (job.get("pages_per_sheet") or 1)),
    }
    if body.printer_name is not None:
        changes["printer_name"] = _resolve_printer(body.printer_name)
    message = _clean_text(body.owner_message) if body.owner_message is not None else None
    updated = db.update_job_settings(job_id, changes, message)
    if updated is None:
        raise HTTPException(status_code=409, detail="This request was already handled")
    return _add_file_availability(updated)


@app.get("/api/jobs/{job_id}", dependencies=[Depends(verify_pin)])
def get_job(job_id: int) -> dict:
    return _add_file_availability(_get_job_or_404(job_id))


@app.get("/api/jobs/{job_id}/preview", dependencies=[Depends(verify_pin)])
def preview_job(job_id: int, as_printed: bool = False, download: bool = False) -> Response:
    """The staged PDF. With ?as_printed=true: page range and pages-per-sheet applied,
    one page per printed side, exactly as it goes to the printer (copies not repeated).
    With ?download=true the file is sent as an attachment, to save and print by hand."""
    job = _get_job_or_404(job_id)
    path = job.get("normalized_pdf_path")
    staging_dir = Path(config.STAGING_DIR).resolve()
    if not path or not Path(path).is_file() or Path(path).resolve().parent != staging_dir:
        raise HTTPException(status_code=410, detail="The staged PDF is no longer available")
    stem = Path(job.get("original_filename") or "document").stem
    headers = {"Cache-Control": "no-store", "X-Content-Type-Options": "nosniff"}
    if not as_printed:
        return FileResponse(path, media_type="application/pdf", filename=f"{stem}.pdf",
                            content_disposition_type="attachment" if download else "inline", headers=headers)
    temp = Path(config.STAGING_DIR) / f"preview-{secrets.token_hex(8)}.tmp.pdf"
    try:
        layout.impose(path, str(temp), page_range=job.get("page_range") or "all",
                      pages_per_sheet=int(job.get("pages_per_sheet") or 1),
                      paper_size=job.get("paper_size") or "A4")
        data = temp.read_bytes()
    finally:
        temp.unlink(missing_ok=True)
    safe_stem = re.sub(r"[^A-Za-z0-9._-]+", "_", stem)[:80] or "document"  # headers must be ASCII
    headers["Content-Disposition"] = f'{"attachment" if download else "inline"}; filename="{safe_stem}-as-printed.pdf"'
    return Response(content=data, media_type="application/pdf", headers=headers)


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
    if job["status"] not in (db.STATUS_FINAL_CHECK, db.STATUS_DONE, db.STATUS_FAILED, db.STATUS_QUEUED):
        raise HTTPException(status_code=409, detail=f"A {job['status']} job cannot be retried")
    normalized_path = job.get("normalized_pdf_path")
    if not normalized_path or not Path(normalized_path).is_file():
        raise HTTPException(status_code=409, detail="Normalized PDF is no longer available")
    updated = db.retry_job(job_id)
    if updated is None:
        raise HTTPException(status_code=409, detail="This job cannot be retried right now")
    return _add_file_availability(updated)


@app.post("/api/jobs/{job_id}/flip/ready", dependencies=[Depends(verify_pin)])
def flip_ready(job_id: int) -> dict:
    """The owner has reloaded the printed stack: print side 2 now."""
    job = _get_job_or_404(job_id)
    if job["status"] != db.STATUS_AWAITING_FLIP:
        raise HTTPException(status_code=409, detail="This job is not waiting for a flip")
    updated = db.backs_ready(job_id)
    if updated is None:
        raise HTTPException(status_code=409, detail="This job is not waiting for a flip")
    return _add_file_availability(updated)


@app.post("/api/jobs/{job_id}/flip/cancel", dependencies=[Depends(verify_pin)])
def flip_cancel(job_id: int) -> dict:
    """Skip side 2; the job finishes with a note and the queue continues."""
    job = _get_job_or_404(job_id)
    if job["status"] != db.STATUS_AWAITING_FLIP:
        raise HTTPException(status_code=409, detail="This job is not waiting for a flip")
    updated = db.cancel_backs(job_id)
    if updated is None:
        raise HTTPException(status_code=409, detail="This job is not waiting for a flip")
    return _add_file_availability(updated)


@app.post("/api/jobs/{job_id}/reprint-backs", dependencies=[Depends(verify_pin)])
def reprint_backs(job_id: int) -> dict:
    """Redo side 2 only (e.g. after a paper jam). Goes back to the flip prompt first."""
    job = _get_job_or_404(job_id)
    if (job.get("duplex") or "simplex") == "simplex":
        raise HTTPException(status_code=409, detail="Only double-sided jobs have backs")
    if job["status"] not in (db.STATUS_FINAL_CHECK, db.STATUS_DONE, db.STATUS_FAILED):
        raise HTTPException(status_code=409, detail="Backs can be reprinted once the job is printed or failed")
    path = job.get("normalized_pdf_path")
    if not path or not Path(path).is_file():
        raise HTTPException(status_code=409, detail="Normalized PDF is no longer available")
    updated = db.reprint_backs(job_id)
    if updated is None:
        raise HTTPException(status_code=409, detail="Another job is waiting for a flip; finish it first")
    return _add_file_availability(updated)


@app.post("/api/jobs/{job_id}/complete", dependencies=[Depends(verify_pin)])
def complete_job(job_id: int) -> dict:
    """Owner checked the prints (or printed a failed job by hand): mark it done.

    The customer then sees that the prints are ready and on their way.
    """
    job = _get_job_or_404(job_id)
    if job["status"] not in (db.STATUS_FINAL_CHECK, db.STATUS_FAILED):
        raise HTTPException(status_code=409, detail="Only jobs in final check (or failed) can be marked checked")
    updated = db.complete_final_check(job_id)
    if updated is None:
        raise HTTPException(status_code=409, detail="This job was already handled")
    return _add_file_availability(updated)


@app.get("/api/settings", dependencies=[Depends(verify_pin)])
def get_settings() -> dict:
    return _settings_view()


@app.put("/api/settings", dependencies=[Depends(verify_pin)])
def put_settings(body: SettingsBody) -> dict:
    values: dict[str, str] = {}
    for key in ("duplex_enabled", "reverse_backs", "rotate_backs"):
        value = getattr(body, key)
        if value is not None:
            values[key] = "true" if value else "false"
    if body.reload_hint is not None:
        values["reload_hint"] = _clean_text(body.reload_hint)
    if body.mark_calibrated:
        values["calibrated_at"] = db._now()
    db.set_settings(values)
    return _settings_view()


@app.post("/api/calibration", status_code=status.HTTP_201_CREATED, dependencies=[Depends(verify_pin)])
def start_calibration(body: Annotated[Optional[CalibrationBody], Body()] = None) -> dict:
    """Queue a 4-page double-sided test so the owner can check page order and rotation."""
    body = body or CalibrationBody()
    paper = _PAPER_ALIASES.get(body.paper_size.strip().lower(), "A4")
    printer = _resolve_printer(body.printer_name)
    config.ensure_runtime_dirs()
    target = Path(config.STAGING_DIR) / f"calibration-{secrets.token_hex(8)}.pdf"
    pages = duplex.make_calibration_pdf(str(target), paper)
    created = db.enqueue_job("Double-sided calibration test.pdf", str(target), str(target), pages,
                             1, "all", "monochrome", paper, printer, customer_name="Calibration test",
                             status=db.STATUS_QUEUED, duplex="long")
    return _add_file_availability(db.get_job(created["id"]) or {})


def _batch_or_404(code: str) -> list[dict]:
    jobs = db.get_batch_jobs(code)
    if not jobs:
        raise HTTPException(status_code=404, detail="Request not found")
    return jobs


@app.post("/api/batches/{code}/approve", dependencies=[Depends(verify_pin)])
def approve_batch(code: str, body: Annotated[Optional[ApproveBody], Body()] = None) -> dict:
    """Approve every file of a request that is still waiting (files already handled are skipped)."""
    jobs = _batch_or_404(code)
    printer = _resolve_printer(body.printer_name) if body and body.printer_name else None
    approved, skipped = [], []
    for job in jobs:
        if job["status"] != db.STATUS_PENDING:
            continue
        path = job.get("normalized_pdf_path")
        if path and Path(path).is_file() and db.approve_job(int(job["id"]), printer) is not None:
            approved.append(int(job["id"]))
        else:
            skipped.append(int(job["id"]))
    if not approved and not skipped:
        raise HTTPException(status_code=409, detail="Nothing in this request is waiting for approval")
    return {"approved": approved, "skipped": skipped,
            "jobs": [_add_file_availability(j) for j in db.get_batch_jobs(code)]}


@app.post("/api/batches/{code}/reject", dependencies=[Depends(verify_pin)])
def reject_batch(code: str, body: Annotated[Optional[RejectBody], Body()] = None) -> dict:
    """Reject every file of a request that is still waiting, with one reason."""
    jobs = _batch_or_404(code)
    reason = _clean_text(body.reason if body else "")
    rejected = []
    for job in jobs:
        updated = db.reject_job(int(job["id"]), reason) if job["status"] == db.STATUS_PENDING else None
        if updated is not None:
            purge_staged_pdf(updated)
            rejected.append(int(job["id"]))
    if not rejected:
        raise HTTPException(status_code=409, detail="Nothing in this request is waiting for approval")
    return {"rejected": rejected, "jobs": [_add_file_availability(j) for j in db.get_batch_jobs(code)]}


@app.delete("/api/jobs/{job_id}")
def remove_job(job_id: int, _: PinAuth) -> dict:
    job = _get_job_or_404(job_id)
    if job["status"] in (db.STATUS_PRINTING, db.STATUS_PRINTING_BACK):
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
    return FileResponse(Path(config.STATIC_DIR) / "admin.html", headers={"Cache-Control": "no-cache"})


app.mount("/", StaticFiles(directory=config.STATIC_DIR, html=True), name="static")


if __name__ == "__main__":
    import uvicorn

    uvicorn.run(app, host=config.API_HOST, port=config.API_PORT, reload=False)

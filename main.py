"""FastAPI surface for the local print queue and PIN-authenticated clients."""
from contextlib import asynccontextmanager
from collections import deque
import os
import secrets
import subprocess
import tempfile
import threading
import time
from pathlib import Path
from typing import Annotated

from fastapi import Depends, FastAPI, File, Form, Header, HTTPException, Query, Request, UploadFile, status

import config
import db
from converter import prepare_document
from worker import run_worker_loop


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


app = FastAPI(title="Local Print Engine", version="2.0", lifespan=lifespan)

_PIN_WINDOW_SECONDS = 5 * 60
_PIN_MAX_FAILURES = 5
_pin_failures: dict[str, deque[float]] = {}
_pin_failures_lock = threading.Lock()


def verify_pin(request: Request, x_print_pin: str | None = Header(default=None)) -> None:
    forwarded_for = request.headers.get("x-forwarded-for", "")
    client_ip = forwarded_for.split(",", 1)[0].strip()
    if not client_ip:
        client_ip = request.client.host if request.client else "unknown"

    now = time.monotonic()
    with _pin_failures_lock:
        for address, history in list(_pin_failures.items()):
            while history and now - history[0] >= _PIN_WINDOW_SECONDS:
                history.popleft()
            if not history:
                _pin_failures.pop(address, None)
        attempts = _pin_failures.setdefault(client_ip, deque())
        while attempts and now - attempts[0] >= _PIN_WINDOW_SECONDS:
            attempts.popleft()
        if len(attempts) >= _PIN_MAX_FAILURES:
            retry_after = max(1, int(_PIN_WINDOW_SECONDS - (now - attempts[0])))
            raise HTTPException(status_code=429, detail="Too many PIN attempts; try again after the window resets",
                                headers={"Retry-After": str(retry_after)})
        if x_print_pin is None or not secrets.compare_digest(x_print_pin, config.PRINT_PIN):
            attempts.append(now)
            raise HTTPException(status_code=status.HTTP_401_UNAUTHORIZED, detail="Invalid or missing print PIN")
        _pin_failures.pop(client_ip, None)


PinAuth = Annotated[None, Depends(verify_pin)]


def _installed_printers() -> list[str]:
    result = subprocess.run(
        ["powershell", "-NoProfile", "-Command", "Get-Printer | Select-Object -ExpandProperty Name"],
        capture_output=True, text=True, check=True, timeout=15,
    )
    return [line.strip() for line in result.stdout.splitlines() if line.strip()]


def _add_file_availability(job: dict) -> dict:
    result = dict(job)
    path = result.get("normalized_pdf_path")
    result["file_available"] = bool(path and os.path.exists(path))
    return result


@app.get("/api/health")
def health() -> dict:
    return {"status": "ok", "dry_run": config.DRY_RUN}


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
    if not 1 <= copies <= 50:
        raise HTTPException(status_code=400, detail="copies must be between 1 and 50")
    if color_mode not in {"color", "monochrome"}:
        raise HTTPException(status_code=400, detail="color_mode must be 'color' or 'monochrome'")
    if paper_size not in {"A4", "Letter"}:
        raise HTTPException(status_code=400, detail="paper_size must be 'A4' or 'Letter'")
    printer_name = printer_name.strip() or "default"
    if printer_name.lower() != "default":
        try:
            printers = _installed_printers()
        except (OSError, subprocess.SubprocessError) as exc:
            raise HTTPException(status_code=500, detail=f"Could not validate printer: {exc}") from exc
        canonical_names = {name.casefold(): name for name in printers}
        if printer_name.casefold() not in canonical_names:
            raise HTTPException(status_code=400, detail="printer_name must match an installed printer")
        printer_name = canonical_names[printer_name.casefold()]

    config.ensure_runtime_dirs()
    temp_path: Path | None = None
    normalized_path: Path | None = None
    max_bytes = config.MAX_UPLOAD_MB * 1024 * 1024
    try:
        # Keep request bytes off memory and enforce the cap while streaming.
        with tempfile.NamedTemporaryFile(prefix="upload-", suffix=Path(file.filename or "").suffix,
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
            normalized, page_count = prepare_document(
                str(temp_path), config.STAGING_DIR, paper_size=paper_size
            )
        except ValueError as exc:
            raise HTTPException(status_code=400, detail=str(exc)) from exc
        normalized_path = Path(normalized)
        original_filename = Path(file.filename or "upload").name
        # The source upload is intentionally transient, so both stored paths
        # reference the retained canonical PDF after conversion.
        job_id = db.enqueue_job(original_filename, str(normalized_path), str(normalized_path),
                                page_count, copies, page_range, color_mode, paper_size, printer_name)
        job = db.get_job(job_id)
        return _add_file_availability(job) if job is not None else {}
    except HTTPException:
        if normalized_path is not None:
            normalized_path.unlink(missing_ok=True)
        raise
    except Exception:
        if normalized_path is not None:
            normalized_path.unlink(missing_ok=True)
        raise
    finally:
        await file.close()
        if temp_path is not None:
            temp_path.unlink(missing_ok=True)


@app.get("/api/jobs", dependencies=[Depends(verify_pin)])
def get_jobs(limit: int = Query(default=20, ge=0)) -> dict:
    return {"jobs": [_add_file_availability(job) for job in db.list_jobs(limit)]}


@app.get("/api/jobs/{job_id}", dependencies=[Depends(verify_pin)])
def get_job(job_id: int) -> dict:
    job = db.get_job(job_id)
    if job is None:
        raise HTTPException(status_code=404, detail="Job not found")
    return _add_file_availability(job)


@app.post("/api/jobs/{job_id}/retry", dependencies=[Depends(verify_pin)])
def retry_job(job_id: int) -> dict:
    job = db.get_job(job_id)
    if job is None:
        raise HTTPException(status_code=404, detail="Job not found")
    if job["status"] == "printing":
        raise HTTPException(status_code=409, detail="A printing job cannot be retried")
    normalized_path = job.get("normalized_pdf_path")
    if not normalized_path or not Path(normalized_path).is_file():
        raise HTTPException(status_code=409, detail="Normalized PDF is no longer available")
    updated = db.retry_job(job_id)
    if updated is None:
        raise HTTPException(status_code=404, detail="Job not found")
    return _add_file_availability(updated)


@app.delete("/api/jobs/{job_id}")
def remove_job(job_id: int, _: PinAuth) -> dict:
    job = db.get_job(job_id)
    if job is None:
        raise HTTPException(status_code=404, detail="Job not found")
    if job["status"] == "printing":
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


# Keep this mount after all API routes so /api/... is always routed to FastAPI.
from fastapi.staticfiles import StaticFiles

Path("static").mkdir(parents=True, exist_ok=True)
app.mount("/", StaticFiles(directory="static", html=True), name="static")


if __name__ == "__main__":
    import uvicorn

    uvicorn.run("main:app", host=config.API_HOST, port=config.API_PORT, reload=False)

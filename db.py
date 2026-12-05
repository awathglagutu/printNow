"""SQLite persistence for print jobs; safe for API/worker concurrency.

Lifecycle:  pending_approval -> queued -> printing -> done | failed
            pending_approval -> rejected
"""
import re
import secrets
import sqlite3
from datetime import datetime, timezone
from typing import Optional

from config import DB_PATH

STATUS_PENDING = "pending_approval"
STATUS_QUEUED = "queued"
STATUS_PRINTING = "printing"
STATUS_DONE = "done"
STATUS_FAILED = "failed"
STATUS_REJECTED = "rejected"
ALL_STATUSES = (STATUS_PENDING, STATUS_QUEUED, STATUS_PRINTING,
                STATUS_DONE, STATUS_FAILED, STATUS_REJECTED)

# Fields a customer may see for their own request (no paths, notes or printer).
PUBLIC_FIELDS = ("tracking_code", "customer_name", "original_filename", "page_count",
                 "copies", "color_mode", "paper_size", "page_range", "status",
                 "rejection_reason", "created_at", "updated_at")

# Unambiguous alphabet (no 0/O, 1/I/L) so codes are easy to read aloud.
_CODE_ALPHABET = "ABCDEFGHJKMNPQRSTUVWXYZ23456789"
_CODE_RE = re.compile(r"^[A-Z0-9]{4}-[A-Z0-9]{4}$")

# Columns added after Phase 1; each is applied with ALTER TABLE when missing.
_MIGRATIONS = {
    "printer_name": "TEXT DEFAULT 'default'",
    "customer_name": "TEXT DEFAULT 'Guest'",
    "customer_note": "TEXT DEFAULT ''",
    # SQLite cannot ADD a UNIQUE column, so uniqueness comes from an index below.
    "tracking_code": "TEXT",
    "rejection_reason": "TEXT",
}


def _now() -> str:
    return datetime.now(timezone.utc).isoformat()


def _connect() -> sqlite3.Connection:
    connection = sqlite3.connect(DB_PATH, timeout=30)
    connection.row_factory = sqlite3.Row
    connection.execute("PRAGMA journal_mode=WAL")
    connection.execute("PRAGMA busy_timeout=30000")
    return connection


def init_db() -> None:
    with _connect() as conn:
        conn.execute("""CREATE TABLE IF NOT EXISTS jobs (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            original_filename TEXT,
            stored_path TEXT,
            normalized_pdf_path TEXT,
            page_count INTEGER,
            copies INTEGER DEFAULT 1,
            page_range TEXT DEFAULT 'all',
            color_mode TEXT DEFAULT 'color',
            paper_size TEXT DEFAULT 'A4',
            printer_name TEXT DEFAULT 'default',
            status TEXT DEFAULT 'pending_approval',
            error_message TEXT,
            customer_name TEXT DEFAULT 'Guest',
            customer_note TEXT DEFAULT '',
            tracking_code TEXT,
            rejection_reason TEXT,
            created_at TEXT,
            updated_at TEXT
        )""")
        columns = {row["name"] for row in conn.execute("PRAGMA table_info(jobs)")}
        for name, definition in _MIGRATIONS.items():
            if name not in columns:
                conn.execute(f"ALTER TABLE jobs ADD COLUMN {name} {definition}")
        conn.execute("CREATE UNIQUE INDEX IF NOT EXISTS idx_jobs_tracking_code ON jobs(tracking_code)")
        conn.execute("CREATE INDEX IF NOT EXISTS idx_jobs_status ON jobs(status)")


def generate_tracking_code() -> str:
    raw = "".join(secrets.choice(_CODE_ALPHABET) for _ in range(8))
    return f"{raw[:4]}-{raw[4:]}"


def normalize_tracking_code(value: str) -> Optional[str]:
    """Accept 'abcd2345', 'ABCD-2345' or ' abcd 2345 '; return canonical form or None."""
    cleaned = re.sub(r"[^A-Za-z0-9]", "", value or "").upper()
    if len(cleaned) != 8:
        return None
    code = f"{cleaned[:4]}-{cleaned[4:]}"
    return code if _CODE_RE.match(code) else None


def enqueue_job(original_filename: str, stored_path: str, normalized_pdf_path: str,
                page_count: int, copies: int = 1, page_range: str = "all",
                color_mode: str = "color", paper_size: str = "A4",
                printer_name: str = "default", customer_name: str = "Guest",
                customer_note: str = "", status: str = STATUS_PENDING) -> dict:
    """Insert a job and return {"id", "tracking_code"}.

    Public requests use the default `pending_approval` status so nothing prints
    until the owner approves. Trusted callers (CLI, PIN upload) may pass `queued`.
    """
    if copies < 1:
        raise ValueError("copies must be at least 1")
    if status not in (STATUS_PENDING, STATUS_QUEUED):
        raise ValueError("new jobs must start as pending_approval or queued")
    now = _now()
    with _connect() as conn:
        for _ in range(10):
            code = generate_tracking_code()
            try:
                cursor = conn.execute("""INSERT INTO jobs
                    (original_filename, stored_path, normalized_pdf_path, page_count,
                     copies, page_range, color_mode, paper_size, printer_name, status,
                     customer_name, customer_note, tracking_code, created_at, updated_at)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)""",
                    (original_filename, stored_path, normalized_pdf_path, page_count,
                     copies, page_range, color_mode, paper_size, printer_name, status,
                     customer_name, customer_note, code, now, now))
                return {"id": int(cursor.lastrowid), "tracking_code": code}
            except sqlite3.IntegrityError:
                continue  # astronomically unlikely code collision; draw again
    raise RuntimeError("Could not allocate a unique tracking code")


def claim_next_job() -> Optional[dict]:
    """Atomically claim the oldest *queued* job, including across processes.

    Only `status = 'queued'` is ever claimed, so pending_approval and rejected
    jobs can never print automatically.
    """
    conn = _connect()
    try:
        conn.execute("BEGIN IMMEDIATE")
        row = conn.execute("SELECT * FROM jobs WHERE status = 'queued' ORDER BY id LIMIT 1").fetchone()
        if row is None:
            conn.commit()
            return None
        now = _now()
        conn.execute("UPDATE jobs SET status = 'printing', updated_at = ? WHERE id = ? AND status = 'queued'",
                     (now, row["id"]))
        claimed = dict(conn.execute("SELECT * FROM jobs WHERE id = ?", (row["id"],)).fetchone())
        conn.commit()
        return claimed
    except Exception:
        conn.rollback()
        raise
    finally:
        conn.close()


def mark_job_done(job_id: int) -> None:
    with _connect() as conn:
        conn.execute("UPDATE jobs SET status='done', error_message=NULL, updated_at=? WHERE id=?",
                     (_now(), job_id))


def mark_job_failed(job_id: int, error_message: str) -> None:
    with _connect() as conn:
        conn.execute("UPDATE jobs SET status='failed', error_message=?, updated_at=? WHERE id=?",
                     (error_message, _now(), job_id))


def list_jobs(limit: int = 20) -> list[dict]:
    """Every pending request (so none is hidden behind history) plus recent others."""
    with _connect() as conn:
        pending = conn.execute(
            "SELECT * FROM jobs WHERE status = 'pending_approval' ORDER BY id DESC LIMIT 500").fetchall()
        others = conn.execute(
            "SELECT * FROM jobs WHERE status != 'pending_approval' ORDER BY id DESC LIMIT ?",
            (max(0, limit),)).fetchall()
        rows = sorted([*pending, *others], key=lambda row: row["id"], reverse=True)
        return [dict(row) for row in rows]


def count_by_status() -> dict[str, int]:
    with _connect() as conn:
        counts = {status: 0 for status in ALL_STATUSES}
        for row in conn.execute("SELECT status, COUNT(*) AS n FROM jobs GROUP BY status"):
            counts[row["status"]] = row["n"]
        return counts


def count_pending() -> int:
    with _connect() as conn:
        return int(conn.execute("SELECT COUNT(*) FROM jobs WHERE status = 'pending_approval'").fetchone()[0])


def get_job(job_id: int) -> Optional[dict]:
    with _connect() as conn:
        row = conn.execute("SELECT * FROM jobs WHERE id=?", (job_id,)).fetchone()
        return dict(row) if row is not None else None


def get_job_by_tracking_code(tracking_code: str) -> Optional[dict]:
    """Return only customer-safe fields for a tracking code, or None."""
    code = normalize_tracking_code(tracking_code)
    if code is None:
        return None
    with _connect() as conn:
        row = conn.execute("SELECT * FROM jobs WHERE tracking_code = ?", (code,)).fetchone()
        if row is None:
            return None
        return {field: row[field] for field in PUBLIC_FIELDS}


def approve_job(job_id: int, printer_name: Optional[str] = None) -> Optional[dict]:
    """pending_approval -> queued. Returns the updated job, or None if not transitioned."""
    with _connect() as conn:
        params: list = [_now()]
        printer_sql = ""
        if printer_name:
            printer_sql = ", printer_name = ?"
            params.append(printer_name)
        params.append(job_id)
        cursor = conn.execute(f"""UPDATE jobs SET status = 'queued', error_message = NULL,
                updated_at = ?{printer_sql}
            WHERE id = ? AND status = 'pending_approval'
              AND normalized_pdf_path IS NOT NULL AND normalized_pdf_path != ''""", params)
        if cursor.rowcount == 0:
            return None
        return dict(conn.execute("SELECT * FROM jobs WHERE id = ?", (job_id,)).fetchone())


def reject_job(job_id: int, reason: str = "") -> Optional[dict]:
    """pending_approval -> rejected. Returns the updated job, or None if not transitioned.

    The staged PDF path is left in place so the caller can delete the file and
    then call clear_job_file_path().
    """
    with _connect() as conn:
        cursor = conn.execute("""UPDATE jobs SET status = 'rejected', rejection_reason = ?, updated_at = ?
            WHERE id = ? AND status = 'pending_approval'""", ((reason or "").strip(), _now(), job_id))
        if cursor.rowcount == 0:
            return None
        return dict(conn.execute("SELECT * FROM jobs WHERE id = ?", (job_id,)).fetchone())


def get_job_id_by_tracking_code(tracking_code: str) -> Optional[int]:
    code = normalize_tracking_code(tracking_code)
    if code is None:
        return None
    with _connect() as conn:
        row = conn.execute("SELECT id FROM jobs WHERE tracking_code = ?", (code,)).fetchone()
        return int(row["id"]) if row else None


def retry_job(job_id: int) -> Optional[dict]:
    """Re-queue a finished job. Never re-queues pending, rejected or printing jobs."""
    with _connect() as conn:
        cursor = conn.execute("""UPDATE jobs SET status='queued', error_message=NULL, updated_at=?
            WHERE id=? AND status IN ('done', 'failed', 'queued')""", (_now(), job_id))
        if cursor.rowcount == 0:
            return None
        row = conn.execute("SELECT * FROM jobs WHERE id=?", (job_id,)).fetchone()
        return dict(row)


def delete_job(job_id: int) -> Optional[dict]:
    with _connect() as conn:
        row = conn.execute("SELECT * FROM jobs WHERE id=?", (job_id,)).fetchone()
        if row is None:
            return None
        result = dict(row)
        conn.execute("DELETE FROM jobs WHERE id=?", (job_id,))
        return result


def get_expired_jobs(retention_minutes: int) -> list[dict]:
    """Return terminal jobs (done/failed/rejected) with retained PDFs older than the retention."""
    retention_minutes = max(0, int(retention_minutes))
    modifier = f"-{retention_minutes} minutes"
    age_operator = "<=" if retention_minutes == 0 else "<"
    with _connect() as conn:
        rows = conn.execute(f"""SELECT * FROM jobs
            WHERE status IN ('done', 'failed', 'rejected')
              AND normalized_pdf_path IS NOT NULL
              AND normalized_pdf_path != ''
              AND datetime(updated_at) {age_operator} datetime('now', ?)
            ORDER BY id""", (modifier,)).fetchall()
        return [dict(row) for row in rows]


def get_stale_pending_jobs(max_age_hours: int) -> list[dict]:
    """Pending requests nobody acted on within the safety cap (0 disables the cap)."""
    if max_age_hours <= 0:
        return []
    with _connect() as conn:
        rows = conn.execute("""SELECT * FROM jobs
            WHERE status = 'pending_approval'
              AND datetime(created_at) < datetime('now', ?)
            ORDER BY id""", (f"-{int(max_age_hours)} hours",)).fetchall()
        return [dict(row) for row in rows]


def clear_job_file_path(job_id: int) -> None:
    """Mark a purged PDF as unavailable while preserving the queue record."""
    with _connect() as conn:
        conn.execute("UPDATE jobs SET normalized_pdf_path='', updated_at=? WHERE id=?",
                     (_now(), job_id))

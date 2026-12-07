"""SQLite persistence for print jobs; safe for API/worker concurrency.

Lifecycle:  pending_approval -> queued -> printing -> final_check -> done
            printing -> failed -> (owner prints it by hand) -> done
            pending_approval -> rejected
final_check waits for the owner to look over the prints; only then does the
customer see "ready, delivering soon" (done).
Double-sided (manual two-pass) jobs pause between the passes:
            printing -> awaiting_flip -> backs_queued -> printing_back -> final_check
While a job is between passes no other job prints, so nothing lands on the
owner's half-printed stack.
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
STATUS_AWAITING_FLIP = "awaiting_flip"
STATUS_BACKS_QUEUED = "backs_queued"
STATUS_PRINTING_BACK = "printing_back"
STATUS_FINAL_CHECK = "final_check"
ALL_STATUSES = (STATUS_PENDING, STATUS_QUEUED, STATUS_PRINTING, STATUS_AWAITING_FLIP,
                STATUS_BACKS_QUEUED, STATUS_PRINTING_BACK, STATUS_FINAL_CHECK, STATUS_DONE,
                STATUS_FAILED, STATUS_REJECTED)
# A job in one of these holds the printer: the queue waits until it finishes.
HOLD_STATUSES = (STATUS_AWAITING_FLIP, STATUS_BACKS_QUEUED, STATUS_PRINTING_BACK)
BACKS_CANCELLED_NOTE = "Backs cancelled - only side 1 was printed"

# Settings the owner can change before approving. requested_<field> keeps what
# the customer originally asked for so changes stay visible to both sides.
ADJUSTABLE_FIELDS = ("copies", "page_range", "color_mode", "paper_size", "duplex", "pages_per_sheet")

# Fields a customer may see for their own request (no paths, notes or printer).
PUBLIC_FIELDS = ("tracking_code", "customer_name", "customer_room", "original_filename", "page_count",
                 "copies", "color_mode", "paper_size", "page_range", "duplex", "pages_per_sheet", "status",
                 "rejection_reason", "owner_message", "print_note", "batch_code", "batch_index",
                 "created_at", "updated_at")

SETTING_DEFAULTS = {
    "duplex_enabled": "true",     # offer double-sided on the customer page
    "reverse_backs": "false",     # calibrated: print backs in reverse sheet order
    "rotate_backs": "false",      # calibrated: turn backs 180 degrees
    "reload_hint": "",            # owner's own words, e.g. "face down, top edge in first"
    "calibrated_at": "",
}

# Unambiguous alphabet (no 0/O, 1/I/L) so codes are easy to read aloud.
_CODE_ALPHABET = "ABCDEFGHJKMNPQRSTUVWXYZ23456789"
_CODE_RE = re.compile(r"^[A-Z0-9]{4}-[A-Z0-9]{4}$")

# Columns added after Phase 1; each is applied with ALTER TABLE when missing.
_MIGRATIONS = {
    "printer_name": "TEXT DEFAULT 'default'",
    "customer_name": "TEXT DEFAULT 'Guest'",
    "customer_note": "TEXT DEFAULT ''",
    # Where to deliver, e.g. "Block A 101".
    "customer_room": "TEXT DEFAULT ''",
    # SQLite cannot ADD a UNIQUE column, so uniqueness comes from an index below.
    "tracking_code": "TEXT",
    "rejection_reason": "TEXT",
    "duplex": "TEXT DEFAULT 'simplex'",
    "requested_copies": "INTEGER",
    "requested_page_range": "TEXT",
    "requested_color_mode": "TEXT",
    "requested_paper_size": "TEXT",
    "requested_duplex": "TEXT",
    "owner_message": "TEXT DEFAULT ''",
    "print_note": "TEXT DEFAULT ''",
    "print_pass": "INTEGER DEFAULT 0",
    "pages_per_sheet": "INTEGER DEFAULT 1",
    "requested_pages_per_sheet": "INTEGER",
    # A customer request can hold up to 5 files ("batch"). They share batch_code,
    # which is the tracking code the customer sees.
    "batch_code": "TEXT",
    "batch_index": "INTEGER DEFAULT 1",
    "batch_size": "INTEGER DEFAULT 1",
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
            customer_room TEXT DEFAULT '',
            tracking_code TEXT,
            rejection_reason TEXT,
            duplex TEXT DEFAULT 'simplex',
            requested_copies INTEGER,
            requested_page_range TEXT,
            requested_color_mode TEXT,
            requested_paper_size TEXT,
            requested_duplex TEXT,
            owner_message TEXT DEFAULT '',
            print_note TEXT DEFAULT '',
            print_pass INTEGER DEFAULT 0,
            pages_per_sheet INTEGER DEFAULT 1,
            requested_pages_per_sheet INTEGER,
            batch_code TEXT,
            batch_index INTEGER DEFAULT 1,
            batch_size INTEGER DEFAULT 1,
            created_at TEXT,
            updated_at TEXT
        )""")
        conn.execute("CREATE TABLE IF NOT EXISTS settings (key TEXT PRIMARY KEY, value TEXT)")
        columns = {row["name"] for row in conn.execute("PRAGMA table_info(jobs)")}
        for name, definition in _MIGRATIONS.items():
            if name not in columns:
                conn.execute(f"ALTER TABLE jobs ADD COLUMN {name} {definition}")
        conn.execute("CREATE UNIQUE INDEX IF NOT EXISTS idx_jobs_tracking_code ON jobs(tracking_code)")
        conn.execute("CREATE INDEX IF NOT EXISTS idx_jobs_status ON jobs(status)")
        # Requests from before batches become one-file batches.
        conn.execute("UPDATE jobs SET batch_code = tracking_code WHERE batch_code IS NULL")
        conn.execute("CREATE INDEX IF NOT EXISTS idx_jobs_batch ON jobs(batch_code)")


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
                customer_note: str = "", status: str = STATUS_PENDING, customer_room: str = "",
                duplex: str = "simplex", pages_per_sheet: int = 1,
                batch_code: Optional[str] = None, batch_index: int = 1, batch_size: int = 1) -> dict:
    """Insert a job and return {"id", "tracking_code", "batch_code"}.

    The first file of a batch passes batch_code=None and its own tracking code
    becomes the batch code; later files pass that code.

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
                     copies, page_range, color_mode, paper_size, duplex, pages_per_sheet,
                     printer_name, status, customer_name, customer_note, customer_room, tracking_code,
                     requested_copies, requested_page_range, requested_color_mode,
                     requested_paper_size, requested_duplex, requested_pages_per_sheet,
                     batch_code, batch_index, batch_size, created_at, updated_at)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)""",
                    (original_filename, stored_path, normalized_pdf_path, page_count,
                     copies, page_range, color_mode, paper_size, duplex, pages_per_sheet,
                     printer_name, status, customer_name, customer_note, customer_room, code,
                     copies, page_range, color_mode, paper_size, duplex, pages_per_sheet,
                     batch_code or code, batch_index, batch_size, now, now))
                return {"id": int(cursor.lastrowid), "tracking_code": code, "batch_code": batch_code or code}
            except sqlite3.IntegrityError:
                continue  # astronomically unlikely code collision; draw again
    raise RuntimeError("Could not allocate a unique tracking code")


def claim_next_job() -> Optional[dict]:
    """Atomically claim the next pass to print, including across processes.

    1. Backs the owner has confirmed (`backs_queued`) go first, as pass 2.
    2. While any job waits between passes, nothing else is claimed.
    3. Otherwise the oldest `queued` job starts as pass 1.

    pending_approval and rejected jobs are never claimed, so they can never
    print automatically.
    """
    conn = _connect()
    try:
        conn.execute("BEGIN IMMEDIATE")
        now = _now()
        row = conn.execute("SELECT * FROM jobs WHERE status = 'backs_queued' ORDER BY id LIMIT 1").fetchone()
        if row is not None:
            conn.execute("""UPDATE jobs SET status = 'printing_back', print_pass = 2, updated_at = ?
                WHERE id = ? AND status = 'backs_queued'""", (now, row["id"]))
        else:
            held = conn.execute("SELECT 1 FROM jobs WHERE status IN ('awaiting_flip', 'printing_back') LIMIT 1").fetchone()
            row = None if held else conn.execute(
                "SELECT * FROM jobs WHERE status = 'queued' ORDER BY id LIMIT 1").fetchone()
            if row is None:
                conn.commit()
                return None
            conn.execute("""UPDATE jobs SET status = 'printing', print_pass = 1, print_note = '',
                updated_at = ? WHERE id = ? AND status = 'queued'""", (now, row["id"]))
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


def mark_final_check(job_id: int) -> None:
    """Printed; waits for the owner to check the prints before it counts as done."""
    with _connect() as conn:
        conn.execute("UPDATE jobs SET status='final_check', error_message=NULL, updated_at=? WHERE id=?",
                     (_now(), job_id))


def complete_final_check(job_id: int) -> Optional[dict]:
    """Owner checked the prints: final_check -> done.

    A failed job the owner printed by hand from the downloaded file can be
    closed the same way. Returns the job, or None if it was in another status.
    """
    with _connect() as conn:
        cursor = conn.execute("""UPDATE jobs SET status='done', error_message=NULL, updated_at=?
            WHERE id=? AND status IN ('final_check', 'failed')""", (_now(), job_id))
        if cursor.rowcount == 0:
            return None
        return dict(conn.execute("SELECT * FROM jobs WHERE id=?", (job_id,)).fetchone())


def mark_awaiting_flip(job_id: int) -> None:
    """Fronts are printed; wait for the owner to reload the stack."""
    with _connect() as conn:
        conn.execute("UPDATE jobs SET status='awaiting_flip', error_message=NULL, updated_at=? WHERE id=?",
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


HISTORY_FILTERS = {
    "done": (STATUS_DONE,),
    "issues": (STATUS_FAILED, STATUS_REJECTED),
}


def list_history(statuses: tuple[str, ...], offset: int, limit: int) -> tuple[list[dict], int]:
    """One page of finished jobs (newest first) and how many there are in total."""
    marks = ",".join("?" for _ in statuses)
    with _connect() as conn:
        total = int(conn.execute(f"SELECT COUNT(*) FROM jobs WHERE status IN ({marks})", statuses).fetchone()[0])
        rows = conn.execute(f"SELECT * FROM jobs WHERE status IN ({marks}) ORDER BY id DESC LIMIT ? OFFSET ?",
                            (*statuses, max(0, limit), max(0, offset))).fetchall()
        return [dict(row) for row in rows], total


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


def adjustments(job: dict) -> list[dict]:
    """What the owner changed compared with the customer's request."""
    changes = []
    for field in ADJUSTABLE_FIELDS:
        requested = job.get(f"requested_{field}")
        current = job.get(field)
        if requested is not None and current is not None and str(requested) != str(current):
            changes.append({"field": field, "requested": requested, "current": current})
    return changes


def get_job_by_tracking_code(tracking_code: str) -> Optional[dict]:
    """Return only customer-safe fields for a tracking code, or None."""
    code = normalize_tracking_code(tracking_code)
    if code is None:
        return None
    with _connect() as conn:
        row = conn.execute("SELECT * FROM jobs WHERE tracking_code = ?", (code,)).fetchone()
        if row is None:
            return None
        public = {field: row[field] for field in PUBLIC_FIELDS}
        public["adjustments"] = adjustments(dict(row))
        return public


def update_job_settings(job_id: int, changes: dict, owner_message: Optional[str] = None) -> Optional[dict]:
    """Owner edits print settings of a pending request. Returns the job, or None if not pending.

    Only ADJUSTABLE_FIELDS plus printer_name are accepted; the caller validates values.
    """
    allowed = {k: v for k, v in changes.items() if k in (*ADJUSTABLE_FIELDS, "printer_name")}
    assignments = [f"{field} = ?" for field in allowed]
    params: list = list(allowed.values())
    if owner_message is not None:
        assignments.append("owner_message = ?")
        params.append(owner_message)
    assignments.append("updated_at = ?")
    params.extend([_now(), job_id])
    with _connect() as conn:
        cursor = conn.execute(f"UPDATE jobs SET {', '.join(assignments)} "
                              "WHERE id = ? AND status = 'pending_approval'", params)
        if cursor.rowcount == 0:
            return None
        return dict(conn.execute("SELECT * FROM jobs WHERE id = ?", (job_id,)).fetchone())


def _flip_transition(job_id: int, from_statuses: tuple[str, ...], to_status: str,
                     extra_sql: str = "", extra_params: tuple = (), require_free: bool = False) -> Optional[dict]:
    conn = _connect()
    try:
        conn.execute("BEGIN IMMEDIATE")
        if require_free and conn.execute(
                "SELECT 1 FROM jobs WHERE status IN ('awaiting_flip', 'backs_queued', 'printing_back') AND id != ?",
                (job_id,)).fetchone():
            conn.commit()
            return None
        marks = ",".join("?" for _ in from_statuses)
        cursor = conn.execute(
            f"UPDATE jobs SET status = ?, updated_at = ?{extra_sql} WHERE id = ? AND status IN ({marks})"
            " AND duplex IN ('long', 'short')",
            (to_status, _now(), *extra_params, job_id, *from_statuses))
        result = None
        if cursor.rowcount:
            result = dict(conn.execute("SELECT * FROM jobs WHERE id = ?", (job_id,)).fetchone())
        conn.commit()
        return result
    except Exception:
        conn.rollback()
        raise
    finally:
        conn.close()


def backs_ready(job_id: int) -> Optional[dict]:
    """Owner reloaded the stack: awaiting_flip -> backs_queued (printed next)."""
    return _flip_transition(job_id, (STATUS_AWAITING_FLIP,), STATUS_BACKS_QUEUED)


def cancel_backs(job_id: int) -> Optional[dict]:
    """Skip side 2: awaiting_flip -> final_check, with a note for both sides."""
    return _flip_transition(job_id, (STATUS_AWAITING_FLIP,), STATUS_FINAL_CHECK,
                            ", print_note = ?", (BACKS_CANCELLED_NOTE,))


def reprint_backs(job_id: int) -> Optional[dict]:
    """Redo side 2 (e.g. after a jam): final_check/done/failed -> awaiting_flip.

    Refused while another job is between passes, so only one stack is ever in play.
    """
    return _flip_transition(job_id, (STATUS_FINAL_CHECK, STATUS_DONE, STATUS_FAILED), STATUS_AWAITING_FLIP,
                            ", print_pass = 1, print_note = '', error_message = NULL", require_free=True)


def recover_interrupted_jobs() -> int:
    """After a restart, jobs left mid-print would block the queue forever: mark them failed."""
    with _connect() as conn:
        cursor = conn.execute("""UPDATE jobs SET status = 'failed', updated_at = ?,
                error_message = 'Interrupted because the print server restarted'
            WHERE status IN ('printing', 'printing_back')""", (_now(),))
        return cursor.rowcount


def get_settings() -> dict[str, str]:
    with _connect() as conn:
        stored = {row["key"]: row["value"] for row in conn.execute("SELECT key, value FROM settings")}
    return {**SETTING_DEFAULTS, **{k: v for k, v in stored.items() if k in SETTING_DEFAULTS}}


def set_settings(values: dict[str, str]) -> dict[str, str]:
    with _connect() as conn:
        for key, value in values.items():
            if key in SETTING_DEFAULTS:
                conn.execute("INSERT INTO settings (key, value) VALUES (?, ?) "
                             "ON CONFLICT(key) DO UPDATE SET value = excluded.value", (key, str(value)))
    return get_settings()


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


def get_batch_jobs(code: str) -> list[dict]:
    """All files of a customer request, in the order they were added."""
    normalized = normalize_tracking_code(code)
    if normalized is None:
        return []
    with _connect() as conn:
        rows = conn.execute("SELECT * FROM jobs WHERE batch_code = ? ORDER BY batch_index, id",
                            (normalized,)).fetchall()
        if not rows:  # a file's own code also finds its request
            owner = conn.execute("SELECT batch_code FROM jobs WHERE tracking_code = ?", (normalized,)).fetchone()
            if owner and owner["batch_code"]:
                rows = conn.execute("SELECT * FROM jobs WHERE batch_code = ? ORDER BY batch_index, id",
                                    (owner["batch_code"],)).fetchall()
        return [dict(row) for row in rows]


def public_job(job: dict) -> dict:
    public = {field: job.get(field) for field in PUBLIC_FIELDS}
    public["adjustments"] = adjustments(job)
    return public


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
        cursor = conn.execute("""UPDATE jobs SET status='queued', error_message=NULL, print_pass=0,
                print_note='', updated_at=?
            WHERE id=? AND status IN ('final_check', 'done', 'failed', 'queued')""", (_now(), job_id))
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


def get_expired_jobs(retention_minutes: int, failed_retention_minutes: Optional[int] = None) -> list[dict]:
    """Return terminal jobs with retained PDFs older than their retention.

    done/rejected use `retention_minutes`. Failed jobs keep their file longer
    (`failed_retention_minutes`) so the owner can still download it and print it
    by hand. final_check jobs are never purged: the owner may need to reprint.
    """
    retention_minutes = max(0, int(retention_minutes))
    failed_minutes = max(retention_minutes, int(failed_retention_minutes if failed_retention_minutes is not None
                                                 else retention_minutes))
    age_operator = "<=" if retention_minutes == 0 else "<"
    with _connect() as conn:
        rows = conn.execute(f"""SELECT * FROM jobs
            WHERE normalized_pdf_path IS NOT NULL
              AND normalized_pdf_path != ''
              AND ((status IN ('done', 'rejected') AND datetime(updated_at) {age_operator} datetime('now', ?))
                OR (status = 'failed' AND datetime(updated_at) < datetime('now', ?)))
            ORDER BY id""", (f"-{retention_minutes} minutes", f"-{failed_minutes} minutes")).fetchall()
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

"""SQLite persistence for print jobs; safe for API/worker concurrency."""
import sqlite3
from datetime import datetime, timezone
from typing import Optional

from config import DB_PATH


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
            status TEXT DEFAULT 'queued',
            error_message TEXT,
            created_at TEXT,
            updated_at TEXT
        )""")
        # Upgrade databases created before printer selection was introduced.
        columns = {row["name"] for row in conn.execute("PRAGMA table_info(jobs)")}
        if "printer_name" not in columns:
            conn.execute("ALTER TABLE jobs ADD COLUMN printer_name TEXT DEFAULT 'default'")


def enqueue_job(original_filename: str, stored_path: str, normalized_pdf_path: str,
                page_count: int, copies: int = 1, page_range: str = "all",
                color_mode: str = "color", paper_size: str = "A4",
                printer_name: str = "default") -> int:
    if copies < 1:
        raise ValueError("copies must be at least 1")
    now = _now()
    with _connect() as conn:
        cursor = conn.execute("""INSERT INTO jobs
            (original_filename, stored_path, normalized_pdf_path, page_count,
             copies, page_range, color_mode, paper_size, printer_name, status, created_at, updated_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, 'queued', ?, ?)""",
            (original_filename, stored_path, normalized_pdf_path, page_count,
             copies, page_range, color_mode, paper_size, printer_name, now, now))
        return int(cursor.lastrowid)


def claim_next_job() -> Optional[dict]:
    """Atomically claim the oldest queued job, including across processes."""
    conn = _connect()
    try:
        conn.execute("BEGIN IMMEDIATE")
        row = conn.execute("SELECT * FROM jobs WHERE status='queued' ORDER BY id LIMIT 1").fetchone()
        if row is None:
            conn.commit()
            return None
        now = _now()
        conn.execute("UPDATE jobs SET status='printing', updated_at=? WHERE id=? AND status='queued'",
                     (now, row['id']))
        claimed = dict(conn.execute("SELECT * FROM jobs WHERE id=?", (row['id'],)).fetchone())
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
    with _connect() as conn:
        rows = conn.execute("SELECT * FROM jobs ORDER BY id DESC LIMIT ?", (max(0, limit),)).fetchall()
        return [dict(row) for row in rows]


def get_job(job_id: int) -> Optional[dict]:
    with _connect() as conn:
        row = conn.execute("SELECT * FROM jobs WHERE id=?", (job_id,)).fetchone()
        return dict(row) if row is not None else None


def retry_job(job_id: int) -> Optional[dict]:
    with _connect() as conn:
        cursor = conn.execute("UPDATE jobs SET status='queued', error_message=NULL, updated_at=? WHERE id=?",
                              (_now(), job_id))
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
    """Return terminal jobs with retained PDFs older than the configured age."""
    retention_minutes = max(0, int(retention_minutes))
    modifier = f"-{retention_minutes} minutes"
    age_operator = "<=" if retention_minutes == 0 else "<"
    with _connect() as conn:
        rows = conn.execute(f"""SELECT * FROM jobs
            WHERE status IN ('done', 'failed')
              AND normalized_pdf_path IS NOT NULL
              AND normalized_pdf_path != ''
              AND datetime(updated_at) {age_operator} datetime('now', ?)
            ORDER BY id""", (modifier,)).fetchall()
        return [dict(row) for row in rows]


def clear_job_file_path(job_id: int) -> None:
    """Mark a purged PDF as unavailable while preserving the queue record."""
    with _connect() as conn:
        conn.execute("UPDATE jobs SET normalized_pdf_path='', updated_at=? WHERE id=?",
                     (_now(), job_id))

"""Converted-but-not-yet-sent documents ("drafts").

Browsers can preview PDFs and images themselves, but not Word files. When a
customer adds a Word file, it is converted on this PC straight away and kept
as a draft so the customer can preview it and see the price. Sending the
request then refers to the draft instead of uploading the file again.

Drafts live in staging/drafts as <token>.pdf + <token>.json and are deleted
after DRAFT_TTL_MINUTES if the customer never sends the request.
"""
from __future__ import annotations

import json
import re
import secrets
import shutil
import time
import uuid
from pathlib import Path
from typing import Optional

import config

DRAFT_TTL_MINUTES = 120
_TOKEN_RE = re.compile(r"^[A-Za-z0-9_-]{20,64}$")


def _dir() -> Path:
    path = Path(config.STAGING_DIR) / "drafts"
    path.mkdir(parents=True, exist_ok=True)
    return path


def _paths(token: str) -> Optional[tuple[Path, Path]]:
    if not _TOKEN_RE.match(token or ""):
        return None
    base = _dir()
    return base / f"{token}.pdf", base / f"{token}.json"


def create(pdf_path: Path, original_filename: str, page_count: int) -> str:
    token = secrets.token_urlsafe(24)
    pdf, meta = _paths(token)  # type: ignore[misc]
    shutil.move(str(pdf_path), pdf)
    meta.write_text(json.dumps({"filename": original_filename, "page_count": page_count,
                                "created": time.time()}), encoding="utf-8")
    return token


def get(token: str) -> Optional[dict]:
    """{"path", "filename", "page_count"} for a live draft, else None."""
    paths = _paths(token)
    if paths is None or not paths[0].is_file() or not paths[1].is_file():
        return None
    try:
        meta = json.loads(paths[1].read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return None
    return {"path": paths[0], "filename": meta.get("filename") or "document",
            "page_count": int(meta.get("page_count") or 0)}


def take(token: str) -> Optional[tuple[Path, int, str]]:
    """Move a draft into staging for printing. Returns (pdf_path, page_count, filename)."""
    draft = get(token)
    if draft is None:
        return None
    target = Path(config.STAGING_DIR) / f"{uuid.uuid4().hex}.pdf"
    shutil.move(str(draft["path"]), target)
    _paths(token)[1].unlink(missing_ok=True)  # type: ignore[index]
    return target, draft["page_count"], draft["filename"]


def cleanup(max_age_minutes: int = DRAFT_TTL_MINUTES) -> int:
    cutoff = time.time() - max_age_minutes * 60
    removed = 0
    for path in _dir().glob("*"):
        try:
            if path.is_file() and path.stat().st_mtime < cutoff:
                path.unlink()
                removed += 1
        except OSError:
            continue
    return removed

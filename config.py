"""Central settings for the local print engine."""
import os
from pathlib import Path

from dotenv import dotenv_values, load_dotenv

# Resolve every path from this file, so the server works no matter which
# folder it is started from (VS Code Run button, another terminal, etc.).
BASE_DIR = Path(__file__).resolve().parent
load_dotenv(BASE_DIR / ".env")


def _int_env(name: str, default: int) -> int:
    try:
        return int(os.getenv(name, str(default)))
    except ValueError:
        return default


DB_PATH = str(BASE_DIR / "jobs.db")
STAGING_DIR = str(BASE_DIR / "staging")
STATIC_DIR = str(BASE_DIR / "static")
SUMATRA_PATH = str(BASE_DIR / "bin" / "SumatraPDF.exe")
POLL_INTERVAL_SECONDS = 2
DRY_RUN = os.getenv("DRY_RUN", "true").lower() == "true"
PRINT_PIN = os.getenv("PRINT_PIN", "123456")
MAX_UPLOAD_MB = 50
MAX_COPIES = 50
# Terminal jobs (done / failed / rejected) keep their staged PDF this long.
FILE_RETENTION_MINUTES = _int_env("FILE_RETENTION_MINUTES", 30)
# Failed jobs keep their PDF longer so the owner can download it and print by hand.
FAILED_FILE_RETENTION_HOURS = _int_env("FAILED_FILE_RETENTION_HOURS", 24)
# Requests still waiting for approval are auto-rejected after this safety cap.
PENDING_RETENTION_HOURS = _int_env("PENDING_RETENTION_HOURS", 24)
# Public request portal limits.
REQUEST_RATE_LIMIT = _int_env("REQUEST_RATE_LIMIT", 10)
REQUEST_RATE_WINDOW_SECONDS = _int_env("REQUEST_RATE_WINDOW_SECONDS", 600)
MAX_PENDING_JOBS = _int_env("MAX_PENDING_JOBS", 100)
MAX_FILES_PER_REQUEST = 5
# Client IP headers (CF-Connecting-IP / X-Forwarded-For) are trusted only when
# the TCP peer is one of these addresses, i.e. a local tunnel such as cloudflared.
TRUSTED_PROXIES = {
    ip.strip() for ip in os.getenv("TRUSTED_PROXIES", "127.0.0.1,::1").split(",") if ip.strip()
}
# Double-sided jobs: before asking the owner to flip, wait for the Windows print
# queue to empty (up to this long), then this many extra seconds for the last
# sheets still inside the printer.
FLIP_WAIT_TIMEOUT_SECONDS = _int_env("FLIP_WAIT_TIMEOUT_SECONDS", 1800)
FLIP_SETTLE_SECONDS = _int_env("FLIP_SETTLE_SECONDS", 8)
API_HOST = "127.0.0.1"
API_PORT = 8000
RUN_EMBEDDED_WORKER = True


def ui_theme() -> str:
    """Customer page theme ("light" or "dark"), set from the controller.

    Read from .env on every call, so a change applies without a restart.
    """
    try:
        value = (dotenv_values(BASE_DIR / ".env").get("UI_THEME") or "light").strip().lower()
    except Exception:
        value = "light"
    return "dark" if value == "dark" else "light"


def ensure_runtime_dirs() -> None:
    """Create local directories needed by the engine."""
    Path(STAGING_DIR).mkdir(parents=True, exist_ok=True)

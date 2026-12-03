"""Central settings for the local print engine."""
import os
from pathlib import Path

from dotenv import load_dotenv

load_dotenv()

DB_PATH = "jobs.db"
STAGING_DIR = "staging"
SUMATRA_PATH = "bin/SumatraPDF.exe"
POLL_INTERVAL_SECONDS = 2
DRY_RUN = os.getenv("DRY_RUN", "true").lower() == "true"
PRINT_PIN = os.getenv("PRINT_PIN", "123456")
MAX_UPLOAD_MB = 50
FILE_RETENTION_MINUTES = int(os.getenv("FILE_RETENTION_MINUTES", "30"))
API_HOST = "127.0.0.1"
API_PORT = 8000
RUN_EMBEDDED_WORKER = True


def ensure_runtime_dirs() -> None:
    """Create local directories needed by the engine."""
    Path(STAGING_DIR).mkdir(parents=True, exist_ok=True)

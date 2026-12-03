"""Normalize supported documents into PDFs suitable for the print engine."""
import shutil
import uuid
from pathlib import Path

from PIL import Image, UnidentifiedImageError
from pypdf import PdfReader

ALLOWED_EXTENSIONS = {".pdf", ".jpg", ".jpeg", ".png"}
# A4 at 300 DPI; maintaining aspect ratio ensures images are never stretched.
A4_SIZE = (2480, 3508)


def prepare_document(input_path: str, staging_dir: str) -> tuple[str, int]:
    source = Path(input_path)
    if not source.is_file():
        raise ValueError(f"Input file does not exist: {input_path}")
    suffix = source.suffix.lower()
    if suffix not in ALLOWED_EXTENSIONS:
        raise ValueError(f"Unsupported file extension: {suffix or '(none)'}")
    destination_dir = Path(staging_dir)
    destination_dir.mkdir(parents=True, exist_ok=True)
    destination = destination_dir / f"{uuid.uuid4().hex}.pdf"

    if suffix == ".pdf":
        try:
            reader = PdfReader(str(source), strict=True)
            if reader.is_encrypted:
                raise ValueError("Encrypted PDFs are not supported")
            count = len(reader.pages)
            if count < 1:
                raise ValueError("PDF contains no pages")
            # Access page metadata to detect malformed page trees before queueing.
            for page in reader.pages:
                _ = page.mediabox
            shutil.copy2(source, destination)
            return str(destination), count
        except Exception as exc:
            destination.unlink(missing_ok=True)
            raise ValueError(f"Could not read PDF: {exc}") from exc

    try:
        with Image.open(source) as opened:
            opened.load()
            image = opened.convert("RGB")
        image.thumbnail(A4_SIZE, Image.Resampling.LANCZOS)
        sheet = Image.new("RGB", A4_SIZE, "white")
        position = ((A4_SIZE[0] - image.width) // 2, (A4_SIZE[1] - image.height) // 2)
        sheet.paste(image, position)
        sheet.save(destination, "PDF", resolution=300.0)
        return str(destination), 1
    except (UnidentifiedImageError, OSError, ValueError) as exc:
        destination.unlink(missing_ok=True)
        raise ValueError(f"Could not read image: {exc}") from exc

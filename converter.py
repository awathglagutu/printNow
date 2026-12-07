"""Normalize supported documents into PDFs suitable for the print engine.

Word documents (.doc/.docx) are converted on this PC with Microsoft Word when
it is installed (needs pywin32), otherwise with LibreOffice (soffice).
"""
import os
import shutil
import subprocess
import tempfile
import threading
import uuid
from pathlib import Path

from PIL import Image, ImageChops, ImageOps, UnidentifiedImageError
from pypdf import PdfReader

OFFICE_EXTENSIONS = {".doc", ".docx"}
ALLOWED_EXTENSIONS = {".pdf", ".jpg", ".jpeg", ".png", *OFFICE_EXTENSIONS}
OFFICE_TIMEOUT_SECONDS = 120
# Word and LibreOffice don't like running two conversions at once.
_office_lock = threading.Lock()


def _find_soffice() -> str | None:
    found = shutil.which("soffice") or shutil.which("soffice.exe")
    if found:
        return found
    for base in (os.environ.get("PROGRAMFILES"), os.environ.get("PROGRAMFILES(X86)")):
        if base:
            candidate = Path(base) / "LibreOffice" / "program" / "soffice.exe"
            if candidate.is_file():
                return str(candidate)
    return None


def _convert_with_word(source: Path, target: Path) -> bool:
    """Microsoft Word through COM. Returns False when Word/pywin32 isn't available."""
    try:
        import pythoncom  # type: ignore[import-not-found]
        import win32com.client  # type: ignore[import-not-found]
    except ImportError:
        return False
    pythoncom.CoInitialize()
    word = None
    try:
        try:
            word = win32com.client.DispatchEx("Word.Application")
        except Exception:  # Word not installed
            return False
        word.Visible = False
        word.DisplayAlerts = 0
        # A dummy password makes protected documents fail at once instead of
        # opening an invisible password prompt that would hang the server.
        document = word.Documents.Open(str(source), ConfirmConversions=False, ReadOnly=True,
                                       AddToRecentFiles=False, PasswordDocument="#printnow#",
                                       Visible=False, NoEncodingDialog=True)
        try:
            document.ExportAsFixedFormat(str(target), 17)  # 17 = wdExportFormatPDF
        finally:
            document.Close(0)
        return True
    except Exception as exc:
        raise ValueError(f"Word could not open this document ({exc.__class__.__name__}). "
                         "It may be password-protected or damaged.") from exc
    finally:
        if word is not None:
            try:
                word.Quit(0)
            except Exception:
                pass
        pythoncom.CoUninitialize()


def _convert_with_libreoffice(source: Path, target: Path) -> bool:
    soffice = _find_soffice()
    if not soffice:
        return False
    with tempfile.TemporaryDirectory(prefix="printnow-office-") as workdir:
        profile = Path(workdir) / "profile"
        result = subprocess.run(
            [soffice, f"-env:UserInstallation={profile.as_uri()}", "--headless", "--norestore",
             "--convert-to", "pdf", "--outdir", workdir, str(source)],
            capture_output=True, timeout=OFFICE_TIMEOUT_SECONDS)
        produced = Path(workdir) / f"{source.stem}.pdf"
        if result.returncode != 0 or not produced.is_file():
            raise ValueError("LibreOffice could not convert this document. It may be damaged.")
        shutil.move(str(produced), target)
    return True


def convert_office_to_pdf(source: Path, target: Path) -> None:
    """Convert a Word document to PDF, or raise ValueError with a customer-friendly reason."""
    if not _office_lock.acquire(timeout=OFFICE_TIMEOUT_SECONDS):
        raise ValueError("The print station is busy converting other documents. Try again shortly.")
    try:
        source = source.resolve()
        target = target.resolve()
        if _convert_with_word(source, target) or _convert_with_libreoffice(source, target):
            if target.is_file() and target.stat().st_size > 0:
                return
            raise ValueError("The document converted to an empty PDF")
        raise ValueError("Word files can't be converted on this print station yet. "
                         "Please save the document as PDF and upload that instead.")
    except subprocess.TimeoutExpired as exc:
        raise ValueError("Converting this document took too long") from exc
    finally:
        _office_lock.release()
PAPER_SIZES_300_DPI = {
    "A4": (2480, 3508),
    "Letter": (2550, 3300),
}
PRINTER_SAFE_MARGIN_PX = 60
TRIM_TOLERANCE = 12


def _trim_uniform_border(image: Image.Image) -> Image.Image:
    """Crop outer pixels close in color to the top-left border pixel."""
    reference = Image.new("RGB", image.size, image.getpixel((0, 0)))
    difference = ImageChops.difference(image, reference).convert("L")
    significant = difference.point(lambda value: 255 if value > TRIM_TOLERANCE else 0)
    bounds = significant.getbbox()
    return image.crop(bounds) if bounds else image


def prepare_document(input_path: str, staging_dir: str, paper_size: str = "A4",
                     trim_margins: bool = False, fit_mode: str = "contain") -> tuple[str, int]:
    source = Path(input_path)
    if not source.is_file():
        raise ValueError(f"Input file does not exist: {input_path}")
    suffix = source.suffix.lower()
    if suffix not in ALLOWED_EXTENSIONS:
        raise ValueError(f"Unsupported file extension: {suffix or '(none)'}")
    if paper_size not in PAPER_SIZES_300_DPI:
        raise ValueError(f"Unsupported paper size: {paper_size}")
    if fit_mode not in {"contain", "cover"}:
        raise ValueError("fit_mode must be 'contain' or 'cover'")
    destination_dir = Path(staging_dir)
    destination_dir.mkdir(parents=True, exist_ok=True)
    destination = destination_dir / f"{uuid.uuid4().hex}.pdf"
    converted: Path | None = None

    if suffix in OFFICE_EXTENSIONS:
        converted = destination_dir / f"{uuid.uuid4().hex}.office.tmp.pdf"
        try:
            convert_office_to_pdf(source, converted)
        except ValueError:
            converted.unlink(missing_ok=True)
            raise
        source, suffix = converted, ".pdf"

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
        finally:
            if converted is not None:
                converted.unlink(missing_ok=True)

    try:
        with Image.open(source) as opened:
            image = ImageOps.exif_transpose(opened)
            image.load()
            # Composite alpha and palette transparency against white before RGB conversion.
            rgba = image.convert("RGBA")
            white_background = Image.new("RGBA", rgba.size, (255, 255, 255, 255))
            image = Image.alpha_composite(white_background, rgba).convert("RGB")

        if trim_margins:
            image = _trim_uniform_border(image)

        canvas_width, canvas_height = PAPER_SIZES_300_DPI[paper_size]
        if image.width > image.height:
            canvas_width, canvas_height = canvas_height, canvas_width
        canvas = (canvas_width, canvas_height)
        target_box = (canvas_width - 2 * PRINTER_SAFE_MARGIN_PX,
                      canvas_height - 2 * PRINTER_SAFE_MARGIN_PX)
        if fit_mode == "cover":
            scaled = ImageOps.fit(image, target_box, method=Image.Resampling.LANCZOS)
        else:
            scaled = ImageOps.contain(image, target_box, method=Image.Resampling.LANCZOS)

        sheet = Image.new("RGB", canvas, (255, 255, 255))
        position = ((canvas_width - scaled.width) // 2, (canvas_height - scaled.height) // 2)
        sheet.paste(scaled, position)
        sheet.save(destination, "PDF", resolution=300.0)
        return str(destination), 1
    except (UnidentifiedImageError, OSError, ValueError) as exc:
        destination.unlink(missing_ok=True)
        raise ValueError(f"Could not read image: {exc}") from exc

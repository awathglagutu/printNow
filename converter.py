"""Normalize supported documents into PDFs suitable for the print engine."""
import shutil
import uuid
from pathlib import Path

from PIL import Image, ImageChops, ImageOps, UnidentifiedImageError
from pypdf import PdfReader

ALLOWED_EXTENSIONS = {".pdf", ".jpg", ".jpeg", ".png"}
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

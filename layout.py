"""Pages-per-sheet ("n-up") layout, shared by printing and the owner's preview.

The rules match static/print-preview.js so the preview shows what prints:

* 1 per sheet: pages print as they are (SumatraPDF fits them to the paper).
* 2 per sheet: portrait pages sit side by side on a landscape sheet;
  landscape pages (slides) stack top and bottom on a portrait sheet.
* 4 per sheet: a 2 x 2 grid, left to right then top to bottom, on a sheet
  with the same orientation as the pages.

Each page is scaled to fit its cell and centred, with a small margin.
"""
from __future__ import annotations

import math
import shutil

from pypdf import PdfReader, PdfWriter, Transformation

PAGES_PER_SHEET = (1, 2, 4)
PAPER_POINTS = {"A4": (595.28, 841.89), "Letter": (612.0, 792.0)}
MARGIN_RATIO = 0.03  # outer margin and gap between cells, as a share of the short side


def selected_pages(page_range: str, page_count: int) -> list[int]:
    """Zero-based page indexes for a validated range like '1-3,5' (order kept, no repeats)."""
    if not page_range or page_range.lower() == "all":
        return list(range(page_count))
    pages: list[int] = []
    seen: set[int] = set()
    for part in page_range.split(","):
        start, _, end = part.partition("-")
        for number in range(int(start), int(end or start) + 1):
            index = number - 1
            if 0 <= index < page_count and index not in seen:
                seen.add(index)
                pages.append(index)
    return pages


def grid(pages_per_sheet: int, landscape_pages: bool) -> tuple[int, int, bool]:
    """(rows, columns, sheet_is_landscape) for a layout."""
    if pages_per_sheet == 2:
        return (2, 1, False) if landscape_pages else (1, 2, True)
    if pages_per_sheet == 4:
        return 2, 2, landscape_pages
    return 1, 1, landscape_pages


def sides_count(page_count: int, page_range: str, pages_per_sheet: int) -> int:
    """Printed sides per copy after the range and pages-per-sheet are applied."""
    pages = len(selected_pages(page_range, page_count)) or page_count
    return math.ceil(pages / max(1, pages_per_sheet))


def _page_size(page) -> tuple[float, float]:
    box = page.cropbox
    width, height = float(box.width), float(box.height)
    if int(page.get("/Rotate", 0) or 0) % 180:
        width, height = height, width
    return width, height


def impose(source: str, destination: str, *, page_range: str = "all", pages_per_sheet: int = 1,
           paper_size: str = "A4") -> int:
    """Write the pages to print (range applied, n-up laid out). Returns its page count."""
    if pages_per_sheet not in PAGES_PER_SHEET:
        raise ValueError("pages_per_sheet must be 1, 2 or 4")
    reader = PdfReader(source)
    indexes = selected_pages(page_range, len(reader.pages))
    if pages_per_sheet == 1 and len(indexes) == len(reader.pages):
        shutil.copyfile(source, destination)
        return len(indexes)

    writer = PdfWriter()
    if pages_per_sheet == 1:
        for index in indexes:
            writer.add_page(reader.pages[index])
    else:
        first_w, first_h = _page_size(reader.pages[indexes[0]])
        rows, cols, sheet_landscape = grid(pages_per_sheet, first_w > first_h)
        paper_w, paper_h = PAPER_POINTS.get(paper_size, PAPER_POINTS["A4"])
        sheet_w, sheet_h = (paper_h, paper_w) if sheet_landscape else (paper_w, paper_h)
        gap = MARGIN_RATIO * min(sheet_w, sheet_h)
        cell_w = (sheet_w - 2 * gap - (cols - 1) * gap) / cols
        cell_h = (sheet_h - 2 * gap - (rows - 1) * gap) / rows
        for start in range(0, len(indexes), pages_per_sheet):
            sheet = writer.add_blank_page(width=sheet_w, height=sheet_h)
            for slot, index in enumerate(indexes[start:start + pages_per_sheet]):
                page = reader.pages[index]
                if int(page.get("/Rotate", 0) or 0) % 360:
                    page.transfer_rotation_to_content()
                box = page.cropbox
                left, bottom = float(box.left), float(box.bottom)
                width, height = float(box.width), float(box.height)
                scale = min(cell_w / width, cell_h / height)
                row, col = divmod(slot, cols)
                x = gap + col * (cell_w + gap) + (cell_w - width * scale) / 2
                y = sheet_h - gap - (row + 1) * cell_h - row * gap + (cell_h - height * scale) / 2
                sheet.merge_transformed_page(
                    page, Transformation().translate(-left, -bottom).scale(scale, scale).translate(x, y))
    with open(destination, "wb") as handle:
        writer.write(handle)
    return len(writer.pages)

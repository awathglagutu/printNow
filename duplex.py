"""Manual double-sided ("two-pass") printing for printers without a duplexer.

Pass 1 prints the fronts. The owner then reloads the printed stack and pass 2
prints the backs. Which way the stack comes out and goes back in differs per
printer, so two calibrated switches decide how the backs are built:

* reverse_backs - print the backs in reverse sheet order
* rotate_backs  - turn every back 180 degrees

A short-edge flip ("calendar style") needs the backs turned 180 degrees
compared with a long-edge flip, so it toggles the rotation.
"""
from __future__ import annotations

import io
import math
from pathlib import Path
from typing import Optional

from PIL import Image, ImageDraw, ImageFont
from pypdf import PdfReader, PdfWriter, Transformation

from layout import selected_pages, sides_count

DUPLEX_MODES = ("simplex", "long", "short")


def sheet_count(page_count: int, page_range: str, copies: int, duplex: str, pages_per_sheet: int = 1) -> int:
    """Physical sheets of paper the job will use."""
    sides = sides_count(page_count, page_range, pages_per_sheet)
    per_copy = math.ceil(sides / 2) if duplex in ("long", "short") else sides
    return per_copy * max(1, copies)


def plan_passes(page_range: str, page_count: int, copies: int) -> tuple[list[int], list[Optional[int]]]:
    """Fronts and backs, collated per copy. A None back is a blank page.

    Each copy is padded on its own, so copy 2 never starts on the back of
    copy 1's last sheet.
    """
    pages = selected_pages(page_range, page_count)
    fronts: list[int] = []
    backs: list[Optional[int]] = []
    for _ in range(max(1, copies)):
        for i in range(0, len(pages), 2):
            fronts.append(pages[i])
            backs.append(pages[i + 1] if i + 1 < len(pages) else None)
    return fronts, backs


def _page_box(page) -> tuple[float, float, float, float]:
    box = page.mediabox
    return float(box.left), float(box.bottom), float(box.width), float(box.height)


def _add_portrait(writer: PdfWriter, page, turn: int) -> None:
    """Append `page` as an upright portrait page with no /Rotate flag.

    Landscape pages are turned 90 degrees here, and `turn` (0 or 180) is added on
    top, by drawing the content rotated. SumatraPDF then has nothing to rotate:
    it auto-rotates landscape pages itself and, by design, never prints a page
    upside down. That undid a 180-degree /Rotate flag, which made short-edge and
    landscape backs come out upside down.
    """
    if int(page.get("/Rotate", 0) or 0) % 360:
        page.transfer_rotation_to_content()
    left, bottom, width, height = _page_box(page)
    angle = (turn + (90 if width > height else 0)) % 360
    out_w, out_h = (height, width) if angle in (90, 270) else (width, height)
    # Shift that puts the rotated content back into the page area (counter-clockwise angles).
    shift = {0: (0, 0), 90: (height, 0), 180: (width, height), 270: (0, width)}[angle]
    sheet = writer.add_blank_page(width=out_w, height=out_h)
    sheet.merge_transformed_page(
        page, Transformation().translate(-left, -bottom).rotate(angle).translate(*shift))


def _add_blank_portrait(writer: PdfWriter, like_page) -> None:
    _, _, width, height = _page_box(like_page)
    writer.add_blank_page(width=min(width, height), height=max(width, height))


def build_pass_pdf(source: str, destination: str, *, pass_number: int, page_range: str,
                   copies: int, duplex: str, reverse_backs: bool, rotate_backs: bool) -> int:
    """Write the PDF for pass 1 (fronts) or pass 2 (backs). Returns its page count.

    Every output page is portrait and unrotated (see _add_portrait), so fronts
    and backs always reach the paper the same way round. Landscape sheets (for
    example 2 pages per sheet) are turned the same direction on both passes.
    """
    if pass_number not in (1, 2):
        raise ValueError("pass_number must be 1 or 2")
    reader = PdfReader(source)
    fronts, backs = plan_passes(page_range, len(reader.pages), copies)
    writer = PdfWriter()
    if pass_number == 1:
        for index in fronts:
            _add_portrait(writer, reader.pages[index], 0)
    else:
        # Flipping on the short edge needs each back turned 180 degrees compared
        # with the long-edge flip that calibration measured.
        turn = 180 if rotate_backs != (duplex == "short") else 0
        order = list(zip(fronts, backs))
        if reverse_backs:
            order.reverse()
        for front_index, back_index in order:
            if back_index is None:
                _add_blank_portrait(writer, reader.pages[front_index])
            else:
                _add_portrait(writer, reader.pages[back_index], turn)
    with open(destination, "wb") as handle:
        writer.write(handle)
    return len(writer.pages)


def _font(size: int):
    for name in ("arialbd.ttf", "arial.ttf", "DejaVuSans-Bold.ttf"):
        try:
            return ImageFont.truetype(name, size)
        except OSError:
            continue
    try:
        return ImageFont.load_default(size=size)
    except TypeError:  # Pillow < 10.1
        return ImageFont.load_default()


def make_calibration_pdf(destination: str, paper_size: str = "A4") -> int:
    """Four numbered pages (two sheets) with a big arrow pointing to the top edge.

    After printing double-sided: sheet 1 should show 1 / 2 and sheet 2 should
    show 3 / 4, all upright.
    """
    width, height = (1240, 1754) if paper_size == "A4" else (1275, 1650)  # 150 dpi
    big, small = _font(520), _font(54)
    images = []
    labels = {1: "FRONT of sheet 1", 2: "BACK of sheet 1", 3: "FRONT of sheet 2", 4: "BACK of sheet 2"}
    for number in range(1, 5):
        image = Image.new("RGB", (width, height), "white")
        draw = ImageDraw.Draw(image)
        cx = width // 2
        draw.polygon([(cx, 120), (cx - 170, 400), (cx + 170, 400)], fill="black")
        draw.rectangle([cx - 55, 400, cx + 55, 640], fill="black")
        draw.text((cx, 1050), str(number), font=big, fill="black", anchor="mm")
        draw.text((cx, 1480), labels[number], font=small, fill="black", anchor="mm")
        draw.text((cx, 1580), "Arrow points to the TOP edge", font=small, fill="#555555", anchor="mm")
        images.append(image)
    buffer = io.BytesIO()
    images[0].save(buffer, "PDF", resolution=150.0, save_all=True, append_images=images[1:])
    Path(destination).write_bytes(buffer.getvalue())
    return len(images)

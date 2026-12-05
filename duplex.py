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
from pypdf import PdfReader, PdfWriter

DUPLEX_MODES = ("simplex", "long", "short")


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


def sheet_count(page_count: int, page_range: str, copies: int, duplex: str) -> int:
    """Physical sheets of paper the job will use."""
    pages = len(selected_pages(page_range, page_count)) or page_count
    per_copy = math.ceil(pages / 2) if duplex in ("long", "short") else pages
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


def build_pass_pdf(source: str, destination: str, *, pass_number: int, page_range: str,
                   copies: int, duplex: str, reverse_backs: bool, rotate_backs: bool) -> int:
    """Write the PDF for pass 1 (fronts) or pass 2 (backs). Returns its page count."""
    if pass_number not in (1, 2):
        raise ValueError("pass_number must be 1 or 2")
    reader = PdfReader(source)
    fronts, backs = plan_passes(page_range, len(reader.pages), copies)
    writer = PdfWriter()
    if pass_number == 1:
        for index in fronts:
            writer.add_page(reader.pages[index])
    else:
        rotate = rotate_backs != (duplex == "short")
        order = list(zip(fronts, backs))
        if reverse_backs:
            order.reverse()
        for front_index, back_index in order:
            if back_index is None:
                box = reader.pages[front_index].mediabox
                page = writer.add_blank_page(width=float(box.width), height=float(box.height))
            else:
                page = writer.add_page(reader.pages[back_index])
            if rotate:
                page.rotate(180)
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

"""Print pricing, per physical sheet of paper.

Rates (sen, i.e. RM 0.01), overridable in .env:
  B&W, 1 side   PRICE_BW_SINGLE      20  (RM0.20)
  B&W, 2 sides  PRICE_BW_DOUBLE      30  (RM0.30)
  Color, 1 side PRICE_COLOR_SINGLE   50  (RM0.50)
  Color, 2 side PRICE_COLOR_DOUBLE   80  (RM0.80)
  COD           PRICE_COD             0  (free)

A double-sided job with an odd number of printed sides leaves its last sheet
printed on one side only; that sheet is charged at the 1-side rate.
static/customer.js repeats this rule so the price shown before sending matches.
"""
from __future__ import annotations

import os

from layout import sides_count


def _sen(name: str, default: int) -> int:
    try:
        return max(0, int(os.getenv(name, str(default))))
    except ValueError:
        return default


RATES = {
    ("monochrome", 1): _sen("PRICE_BW_SINGLE", 20),
    ("monochrome", 2): _sen("PRICE_BW_DOUBLE", 30),
    ("color", 1): _sen("PRICE_COLOR_SINGLE", 50),
    ("color", 2): _sen("PRICE_COLOR_DOUBLE", 80),
}
COD_FEE = _sen("PRICE_COD", 0)


def public_rates() -> dict:
    """Shape sent to the customer page and the owner app."""
    return {
        "bw_single": RATES[("monochrome", 1)],
        "bw_double": RATES[("monochrome", 2)],
        "color_single": RATES[("color", 1)],
        "color_double": RATES[("color", 2)],
        "cod": COD_FEE,
        "currency": "RM",
    }


def job_price(job: dict) -> int:
    """Price of one print job in sen."""
    color = "monochrome" if job.get("color_mode") == "monochrome" else "color"
    sides = sides_count(int(job.get("page_count") or 0), job.get("page_range") or "all",
                        int(job.get("pages_per_sheet") or 1))
    if job.get("duplex") in ("long", "short"):
        per_copy = (sides // 2) * RATES[(color, 2)] + (sides % 2) * RATES[(color, 1)]
    else:
        per_copy = sides * RATES[(color, 1)]
    return per_copy * max(1, int(job.get("copies") or 1))


def format_rm(sen: int) -> str:
    return f"RM{sen / 100:.2f}"

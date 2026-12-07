"""Wait for the Windows print queue to drain.

SumatraPDF's -exit-when-done returns as soon as a job has been handed to the
Windows spooler, not when the paper has come out. For a double-sided job the
owner must not be told to flip the stack until every earlier job and all the
fronts have physically printed, so the worker waits here first.

Uses winspool through ctypes, so no extra package is needed. On any other OS,
or if the printer can't be queried, it returns straight away (old behaviour).
"""
from __future__ import annotations

import ctypes
import logging
import sys
import time

logger = logging.getLogger(__name__)

# JOB_INFO_1.Status bits for jobs that are finished but may still be listed
# (for example when "Keep printed documents" is on).
_FINISHED = 0x00000004 | 0x00000080 | 0x00000100 | 0x00001000  # DELETING | PRINTED | DELETED | COMPLETE

if sys.platform == "win32":
    from ctypes import wintypes

    class _SYSTEMTIME(ctypes.Structure):
        _fields_ = [(name, wintypes.WORD) for name in (
            "wYear", "wMonth", "wDayOfWeek", "wDay", "wHour", "wMinute", "wSecond", "wMilliseconds")]

    class _JOB_INFO_1(ctypes.Structure):
        _fields_ = [
            ("JobId", wintypes.DWORD),
            ("pPrinterName", wintypes.LPWSTR),
            ("pMachineName", wintypes.LPWSTR),
            ("pUserName", wintypes.LPWSTR),
            ("pDocument", wintypes.LPWSTR),
            ("pDatatype", wintypes.LPWSTR),
            ("pStatus", wintypes.LPWSTR),
            ("Status", wintypes.DWORD),
            ("Priority", wintypes.DWORD),
            ("Position", wintypes.DWORD),
            ("TotalPages", wintypes.DWORD),
            ("PagesPrinted", wintypes.DWORD),
            ("Submitted", _SYSTEMTIME),
        ]

    _winspool = ctypes.WinDLL("winspool.drv", use_last_error=True)
    _winspool.GetDefaultPrinterW.argtypes = [wintypes.LPWSTR, ctypes.POINTER(wintypes.DWORD)]
    _winspool.GetDefaultPrinterW.restype = wintypes.BOOL
    _winspool.OpenPrinterW.argtypes = [wintypes.LPWSTR, ctypes.POINTER(wintypes.HANDLE), ctypes.c_void_p]
    _winspool.OpenPrinterW.restype = wintypes.BOOL
    _winspool.ClosePrinter.argtypes = [wintypes.HANDLE]
    _winspool.ClosePrinter.restype = wintypes.BOOL
    _winspool.EnumJobsW.argtypes = [wintypes.HANDLE, wintypes.DWORD, wintypes.DWORD, wintypes.DWORD,
                                    ctypes.c_void_p, wintypes.DWORD,
                                    ctypes.POINTER(wintypes.DWORD), ctypes.POINTER(wintypes.DWORD)]
    _winspool.EnumJobsW.restype = wintypes.BOOL


def _resolve_printer(printer_name: str | None) -> str | None:
    name = (printer_name or "default").strip()
    if name.lower() != "default":
        return name
    size = wintypes.DWORD(0)
    _winspool.GetDefaultPrinterW(None, ctypes.byref(size))
    if size.value == 0:
        return None
    buffer = ctypes.create_unicode_buffer(size.value)
    if not _winspool.GetDefaultPrinterW(buffer, ctypes.byref(size)):
        return None
    return buffer.value


def active_job_count(printer_name: str | None) -> int | None:
    """Unfinished jobs in the printer's queue, or None if it can't be read."""
    if sys.platform != "win32":
        return None
    name = _resolve_printer(printer_name)
    if not name:
        return None
    handle = wintypes.HANDLE()
    if not _winspool.OpenPrinterW(name, ctypes.byref(handle), None):
        return None
    try:
        for _ in range(5):  # the queue can grow between the two calls; retry
            needed, returned = wintypes.DWORD(0), wintypes.DWORD(0)
            if _winspool.EnumJobsW(handle, 0, 0xFFFFFFFF, 1, None, 0,
                                   ctypes.byref(needed), ctypes.byref(returned)):
                return 0
            if needed.value == 0:
                return None
            buffer = ctypes.create_string_buffer(needed.value)
            if not _winspool.EnumJobsW(handle, 0, 0xFFFFFFFF, 1, buffer, needed,
                                       ctypes.byref(needed), ctypes.byref(returned)):
                continue
            jobs = ctypes.cast(buffer, ctypes.POINTER(_JOB_INFO_1))
            return sum(1 for i in range(returned.value) if not jobs[i].Status & _FINISHED)
        return None
    finally:
        _winspool.ClosePrinter(handle)


def wait_until_idle(printer_name: str | None, *, timeout_seconds: float,
                    settle_seconds: float, poll_seconds: float = 2.0) -> bool:
    """Block until the queue has no unfinished jobs, then wait `settle_seconds`.

    Returns True when the queue drained, False on timeout or when the queue
    can't be read (the caller carries on either way).
    """
    deadline = time.monotonic() + max(0.0, timeout_seconds)
    logged = False
    while True:
        count = active_job_count(printer_name)
        if count is None:
            logger.warning("Could not read the print queue for %r; not waiting", printer_name or "default")
            return False
        if count == 0:
            break
        if not logged:
            logger.info("Waiting for %s job(s) in the print queue to finish", count)
            logged = True
        if time.monotonic() >= deadline:
            logger.warning("Print queue still busy after %ss; continuing anyway", timeout_seconds)
            return False
        time.sleep(poll_seconds)
    # The spooler empties once the data is sent; the printer may still be
    # pushing the last sheets out.
    if settle_seconds > 0:
        time.sleep(settle_seconds)
    return True

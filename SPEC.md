# PrintNow contract

PrintNow is a public print-request portal with owner approval. Customers upload
files at `/`; nothing prints until the owner approves it at `/admin` or in the
Flutter owner app (`owner_app/`).

## Database

SQLite database: `jobs.db`, table: `jobs`.

```sql
CREATE TABLE IF NOT EXISTS jobs (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    original_filename TEXT,
    stored_path TEXT,
    normalized_pdf_path TEXT,
    page_count INTEGER,
    copies INTEGER DEFAULT 1,
    page_range TEXT DEFAULT 'all',
    color_mode TEXT DEFAULT 'color',
    paper_size TEXT DEFAULT 'A4',
    printer_name TEXT DEFAULT 'default',
    status TEXT DEFAULT 'pending_approval',
    error_message TEXT,
    customer_name TEXT DEFAULT 'Guest',
    customer_note TEXT DEFAULT '',
    tracking_code TEXT,              -- unique via idx_jobs_tracking_code
    rejection_reason TEXT,
    duplex TEXT DEFAULT 'simplex',   -- simplex | long | short
    requested_copies INTEGER,        -- requested_*: what the customer asked for
    requested_page_range TEXT,
    requested_color_mode TEXT,
    requested_paper_size TEXT,
    requested_duplex TEXT,
    owner_message TEXT DEFAULT '',   -- owner's note shown to the customer
    print_note TEXT DEFAULT '',      -- e.g. "Backs cancelled - only side 1 was printed"
    print_pass INTEGER DEFAULT 0,    -- 1 = fronts, 2 = backs
    created_at TEXT,
    updated_at TEXT
);
CREATE UNIQUE INDEX IF NOT EXISTS idx_jobs_tracking_code ON jobs(tracking_code);
CREATE INDEX IF NOT EXISTS idx_jobs_status ON jobs(status);
CREATE TABLE IF NOT EXISTS settings (key TEXT PRIMARY KEY, value TEXT);
```

Existing `jobs.db` files are upgraded on start-up: every missing column
(`printer_name`, `customer_name`, `customer_note`, `tracking_code`,
`rejection_reason`, `duplex`, `requested_*`, `owner_message`, `print_note`,
`print_pass`) is added with `ALTER TABLE`. SQLite cannot add a `UNIQUE`
column, so uniqueness of `tracking_code` comes from the unique index (older rows
keep `NULL`, which the index allows). Timestamps are UTC ISO 8601 text.

### Status lifecycle

```
pending_approval ──approve──▶ queued ──worker──▶ printing ──▶ done
        │                                              └──▶ failed ──retry──▶ queued
        └──reject / customer cancel / 24 h expiry──▶ rejected

Double-sided (manual two-pass):
queued ─▶ printing (fronts) ─▶ awaiting_flip ──owner "Backs ready"──▶ backs_queued ─▶ printing_back ─▶ done
                                     └──owner "Cancel backs"──▶ done (print_note set)
done / failed ──"Reprint backs"──▶ awaiting_flip
```

| Status | Meaning |
| --- | --- |
| `pending_approval` | Public request waiting for the owner. Never printed automatically. |
| `queued` | Approved (or owner's own upload); the worker will print it. |
| `printing` | Claimed by the worker. |
| `done` | Printed. |
| `failed` | Printing failed; `error_message` explains why. |
| `rejected` | Owner rejected, customer cancelled, or request expired. `rejection_reason` is shown to the customer. |
| `awaiting_flip` | Double-sided: fronts printed; waiting for the owner to reload the stack. |
| `backs_queued` | Owner confirmed the reload; backs print next. |
| `printing_back` | Backs are printing. |

The worker claims `backs_queued` first, then `queued`. While any job is
`awaiting_flip` or `printing_back`, no `queued` job is claimed, so nothing
prints onto the owner's half-done stack. `pending_approval` and `rejected` are
never claimed. On start-up, jobs left in `printing` / `printing_back` by a crash
are marked `failed` so they can't block the queue.

### Double-sided printing (no duplex unit)

`duplex.py` builds two temporary PDFs from the staged file when each pass starts:

* **Fronts:** pages 1, 3, 5… of the selected range.
* **Backs:** pages 2, 4, 6…, with a blank page when a copy has an odd page count.
  Copies are collated and padded per copy.
* `reverse_backs` puts the backs in reverse sheet order; `rotate_backs` turns
  them 180°. A short-edge flip toggles the rotation.

Both settings come from calibration. Page range and copies are already inside
the pass PDFs, so SumatraPDF gets only color, `fit` and paper flags for them.
`sheets` in API responses is the physical sheet count (double-sided =
`ceil(pages / 2) × copies`).

### Tracking codes

Each upload gets a random code like `K7PQ-2XMD`: 8 characters from an
unambiguous 31-character alphabet (no `0/O/1/I/L`), about 8.5 × 10¹¹
combinations. Lookups ignore case and the dash, so `k7pq2xmd` also works.

## Public API (no PIN)

Client IPs come from `CF-Connecting-IP` / `X-Forwarded-For` only when the TCP
peer is in `TRUSTED_PROXIES` (default `127.0.0.1,::1`, the local cloudflared
process). Otherwise the socket address is used, so forged headers cannot dodge
rate limits.

### `GET /api/health`

`200 {"status":"ok","dry_run":true,"version":"3.0"}`

### `POST /api/requests` (`multipart/form-data`)

| Field | Default | Rules |
| --- | --- | --- |
| `file` | required | `.pdf`, `.jpg`, `.jpeg`, `.png`; max 50 MB; extension checked before streaming |
| `customer_name` | required | 1–60 characters after trimming; control characters removed |
| `customer_note` | `""` | max 200 characters |
| `copies` | `1` | 1–50 |
| `duplex` | `simplex` | `simplex`, `long` or `short`; refused while the owner has double-sided switched off |
| `page_range` | `all` | `all` or `^\d+(-\d+)?(,\d+(-\d+)?)*$`, every page ≤ `page_count` |
| `color_mode` | `color` | `color` or `monochrome` (`grayscale`/`bw` accepted as aliases) |
| `paper_size` | `A4` | `A4` or `Letter` |

`page_range` is validated strictly because it goes straight into SumatraPDF's
comma-separated `-print-settings`; without the check, `1,99x` would add 99
copies.

Returns `201` with the same public object as `GET /api/requests/{tracking_code}`.

Errors: `400` validation, `413` too large, `429` more than `REQUEST_RATE_LIMIT`
(10) submissions per `REQUEST_RATE_WINDOW_SECONDS` (600) per IP (with
`Retry-After`), `503` when `MAX_PENDING_JOBS` (100) requests are already
waiting.

### `GET /api/requests/{tracking_code}`

Returns `200` with only the customer-safe fields `tracking_code`,
`customer_name`, `original_filename`, `page_count`, `copies`, `color_mode`,
`paper_size`, `page_range`, `duplex`, `status`, `rejection_reason`,
`owner_message`, `print_note`, `sheets`, `adjustments` (list of
`{"field","requested","current"}` for settings the owner changed), `created_at`
and `updated_at`. No paths, notes, printer names or errors are included. Unknown
code: `404`. Limited to 120 lookups per minute per IP.

### `DELETE /api/requests/{tracking_code}`

Customer cancels their own request. Allowed only while `pending_approval`; it
becomes `rejected` with reason `Cancelled by customer` and the staged PDF is
deleted. Returns the public object; `409` when the request is no longer pending.

### `GET /api/settings/public`

`{"duplex_enabled": true}`. The customer page hides the Sides option when it's false.

## Owner API (`X-Print-Pin` required)

Missing or wrong PIN: `401 {"detail":"Invalid or missing print PIN"}`. Five
failures from one IP in five minutes: `429` until the window clears.

| Route | Behaviour |
| --- | --- |
| `POST /api/auth/verify` | `{"authenticated":true}` |
| `GET /api/printers` | `{"printers":[...]}` (installed Windows printers) |
| `GET /api/jobs?limit=50` | `{"jobs":[...],"counts":{status:n},"pending_count":n,"settings":{...}}`. **All** pending requests are always included, plus the `limit` (0–500) most recent other jobs. Each job has every column plus `file_available`, `sheets` and `adjustments`. |
| `GET /api/jobs/{id}` | One job object, or `404`. |
| `PATCH /api/jobs/{id}` | Edit a pending request: any of `copies`, `page_range`, `color_mode`, `paper_size`, `duplex`, `printer_name`, `owner_message` (≤ 200 characters). Validated like an upload. The original values stay in `requested_*` and show as `adjustments`. `409` if not pending. |
| `POST /api/jobs/{id}/flip/ready` | `awaiting_flip` → `backs_queued`. `409` otherwise. |
| `POST /api/jobs/{id}/flip/cancel` | `awaiting_flip` → `done` with `print_note`. The queue resumes. |
| `POST /api/jobs/{id}/reprint-backs` | Double-sided `done`/`failed` job with its PDF → `awaiting_flip` (side 2 only). `409` while another job is between passes. |
| `GET /api/settings` / `PUT /api/settings` | `{"duplex_enabled","reverse_backs","rotate_backs","reload_hint","calibrated_at"}`. PUT takes any subset plus `"mark_calibrated": true`. |
| `POST /api/calibration` | Queue the 4-page double-sided test (optional `{"printer_name","paper_size"}`). |
| `GET /api/jobs/{id}/preview` | Streams the staged PDF (`application/pdf`, `Content-Disposition: inline`, `Cache-Control: no-store`). `410` when the file is gone. |
| `POST /api/jobs/{id}/approve` | Optional JSON `{"printer_name":"..."}`. `pending_approval` → `queued`. `409` if not pending or the staged PDF is missing; `400` for an unknown printer. |
| `POST /api/jobs/{id}/reject` | Optional JSON `{"reason":"..."}` (≤ 200 characters). `pending_approval` → `rejected`; deletes the staged PDF and clears `normalized_pdf_path`. `409` if not pending. |
| `POST /api/jobs/{id}/retry` | `done`/`failed` → `queued` (both sides again for double-sided). `409` for any other status, or when the PDF is purged. |
| `DELETE /api/jobs/{id}` | Deletes the job and its PDF. `409` while `printing` or `printing_back`. Deleting an `awaiting_flip` job releases the queue. |
| `POST /api/jobs` | The owner's own direct upload (same fields as Phase 2 plus `printer_name`). Skips approval (`queued`). |

Approve and reject are atomic (`UPDATE … WHERE status='pending_approval'`), so
a double tap or two owners acting at once can never print a job twice.

## Pages

* `/` → `static/index.html` + `customer.js`: the customer portal.
* `/admin` → `static/admin.html` + `admin.js`: the owner dashboard.

## Retention and runtime settings (`.env`)

| Variable | Default | Meaning |
| --- | --- | --- |
| `PRINT_PIN` | `123456` | Owner PIN |
| `DRY_RUN` | `true` | Simulate printing |
| `FILE_RETENTION_MINUTES` | `30` | How long `done` / `failed` / `rejected` jobs keep their PDF (`0` = purge right away) |
| `PENDING_RETENTION_HOURS` | `24` | Pending requests older than this are auto-rejected ("Request expired before it was reviewed") and their PDF is purged. `0` disables the cap. |
| `REQUEST_RATE_LIMIT` / `REQUEST_RATE_WINDOW_SECONDS` | `10` / `600` | Public upload rate limit per IP |
| `MAX_PENDING_JOBS` | `100` | Cap on requests waiting at once (protects disk) |
| `TRUSTED_PROXIES` | `127.0.0.1,::1` | Peers whose forwarded-IP headers are trusted |

Job history stays in SQLite after a file is purged, with `normalized_pdf_path`
set to `''` and `file_available: false`.

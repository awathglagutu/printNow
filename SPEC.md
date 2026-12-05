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
    created_at TEXT,
    updated_at TEXT
);
CREATE UNIQUE INDEX IF NOT EXISTS idx_jobs_tracking_code ON jobs(tracking_code);
CREATE INDEX IF NOT EXISTS idx_jobs_status ON jobs(status);
```

Existing `jobs.db` files are upgraded on start-up: every missing column
(`printer_name`, `customer_name`, `customer_note`, `tracking_code`,
`rejection_reason`) is added with `ALTER TABLE`. SQLite cannot add a `UNIQUE`
column, so uniqueness of `tracking_code` comes from the unique index (older rows
keep `NULL`, which the index allows). Timestamps are UTC ISO 8601 text.

### Status lifecycle

```
pending_approval ──approve──▶ queued ──worker──▶ printing ──▶ done
        │                                              └──▶ failed ──retry──▶ queued
        └──reject / customer cancel / 24 h expiry──▶ rejected
```

| Status | Meaning |
| --- | --- |
| `pending_approval` | Public request waiting for the owner. Never printed automatically. |
| `queued` | Approved (or owner's own upload); the worker will print it. |
| `printing` | Claimed by the worker. |
| `done` | Printed. |
| `failed` | Printing failed; `error_message` explains why. |
| `rejected` | Owner rejected, customer cancelled, or request expired. `rejection_reason` is shown to the customer. |

The worker claims jobs with `WHERE status = 'queued'` only.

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
| `page_range` | `all` | `all` or `^\d+(-\d+)?(,\d+(-\d+)?)*$`, every page ≤ `page_count` |
| `color_mode` | `color` | `color` or `monochrome` (`grayscale`/`bw` accepted as aliases) |
| `paper_size` | `A4` | `A4` or `Letter` |

`page_range` is validated strictly because it goes straight into SumatraPDF's
comma-separated `-print-settings`; without the check, `1,99x` would add 99
copies.

Returns `201`:

```json
{"tracking_code":"K7PQ-2XMD","status":"pending_approval","customer_name":"Aisyah","original_filename":"notes.pdf","page_count":3,"copies":2,"color_mode":"monochrome","paper_size":"A4","page_range":"1-2","created_at":"2026-12-05T06:41:52+00:00"}
```

Errors: `400` validation, `413` too large, `429` more than `REQUEST_RATE_LIMIT`
(10) submissions per `REQUEST_RATE_WINDOW_SECONDS` (600) per IP (with
`Retry-After`), `503` when `MAX_PENDING_JOBS` (100) requests are already
waiting.

### `GET /api/requests/{tracking_code}`

Returns `200` with only the customer-safe fields `tracking_code`,
`customer_name`, `original_filename`, `page_count`, `copies`, `color_mode`,
`paper_size`, `page_range`, `status`, `rejection_reason`, `created_at`, and
`updated_at`. No paths, notes, printer names or errors are included. Unknown
code: `404`. Limited to 120 lookups per minute per IP.

### `DELETE /api/requests/{tracking_code}`

Customer cancels their own request. Allowed only while `pending_approval`; it
becomes `rejected` with reason `Cancelled by customer` and the staged PDF is
deleted. Returns the public object; `409` when the request is no longer pending.

## Owner API (`X-Print-Pin` required)

Missing or wrong PIN: `401 {"detail":"Invalid or missing print PIN"}`. Five
failures from one IP in five minutes: `429` until the window clears.

| Route | Behaviour |
| --- | --- |
| `POST /api/auth/verify` | `{"authenticated":true}` |
| `GET /api/printers` | `{"printers":[...]}` (installed Windows printers) |
| `GET /api/jobs?limit=50` | `{"jobs":[...],"counts":{status:n},"pending_count":n}`. **All** pending requests are always included, plus the `limit` (0–500) most recent other jobs. Each job has every column plus `file_available`. |
| `GET /api/jobs/{id}` | One job object, or `404`. |
| `GET /api/jobs/{id}/preview` | Streams the staged PDF (`application/pdf`, `Content-Disposition: inline`, `Cache-Control: no-store`). `410` when the file is gone. |
| `POST /api/jobs/{id}/approve` | Optional JSON `{"printer_name":"..."}`. `pending_approval` → `queued`. `409` if not pending or the staged PDF is missing; `400` for an unknown printer. |
| `POST /api/jobs/{id}/reject` | Optional JSON `{"reason":"..."}` (≤ 200 characters). `pending_approval` → `rejected`; deletes the staged PDF and clears `normalized_pdf_path`. `409` if not pending. |
| `POST /api/jobs/{id}/retry` | `done`/`failed` → `queued`. `409` for `printing`, `pending_approval` or `rejected`, or when the PDF is purged. |
| `DELETE /api/jobs/{id}` | Deletes the job and its PDF. `409` while `printing`. |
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

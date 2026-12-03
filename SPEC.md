# Phase 1: local print queue contract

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
    status TEXT DEFAULT 'queued',
    error_message TEXT,
    created_at TEXT,
    updated_at TEXT
);
```

`status` values are `queued` (waiting), `printing` (claimed by a worker),
`done` (completed), and `failed` (printing or validation failed). Timestamps are
UTC ISO 8601 text. `stored_path` identifies the original input; the normalized
PDF is at `normalized_pdf_path`. These names and values are the shared contract
for later API and UI phases.

Existing `jobs.db` files are upgraded on initialization by adding
`printer_name TEXT DEFAULT 'default'` when the column is absent.

## Phase 2 API Contract

All routes below are served by the local FastAPI application. Every `/api/jobs`
route and every `/api/auth/` route requires the `X-Print-Pin` HTTP header. The
value is compared to `PRINT_PIN` (default `123456`). Missing or incorrect PINs
return `401` with `{"detail":"Invalid or missing print PIN"}`. After five
failed PIN attempts from one client IP in five minutes, protected requests from
that IP return `429` until the attempt window expires. The health route is
public. JSON job objects use the exact `jobs` column names listed above; list
and single-job GET responses also add `file_available`, a boolean indicating
whether `normalized_pdf_path` exists on disk.

### `GET /api/health` (public)

Returns `200`:

```json
{"status":"ok","dry_run":true}
```

`dry_run` reflects the server's `DRY_RUN` setting.

### `POST /api/auth/verify`

Requires `X-Print-Pin`. Returns `200`:

```json
{"authenticated":true}
```

### `POST /api/jobs`

Requires `X-Print-Pin` and `multipart/form-data` with these fields:

| Field | Type | Default | Accepted values |
| --- | --- | --- | --- |
| `file` | file | required | PDF, JPG/JPEG, or PNG; maximum 50 MB |
| `copies` | integer | `1` | 1 through 50 |
| `page_range` | string | `all` | `all` or a SumatraPDF page range |
| `color_mode` | string | `color` | `color`, `monochrome` |
| `paper_size` | string | `A4` | `A4`, `Letter` |
| `printer_name` | string | `default` | `default` or an installed Windows printer name |

Returns `201` and the full job object, for example:

```json
{"id":1,"original_filename":"sample.jpg","stored_path":"staging/abc.pdf","normalized_pdf_path":"staging/abc.pdf","page_count":1,"copies":1,"page_range":"all","color_mode":"color","paper_size":"A4","printer_name":"default","status":"queued","error_message":null,"created_at":"2026-01-01T00:00:00+00:00","updated_at":"2026-01-01T00:00:00+00:00","file_available":true}
```

Unsupported/corrupt/empty uploads and invalid option values return `400`;
uploads larger than the configured limit return `413`.

### `GET /api/printers`

Requires `X-Print-Pin`. Returns `200` with the installed Windows printer names:

```json
{"printers":["Office Printer","Label Printer"]}
```

The `default` selection uses the system default printer. A named printer must
match an installed printer (case-insensitively); unknown names return `400`.

### `GET /api/jobs?limit=20`

Requires `X-Print-Pin`. `limit` is optional and defaults to 20. Returns `200`:

```json
{"jobs":[{"id":1,"original_filename":"sample.jpg","stored_path":"staging/abc.pdf","normalized_pdf_path":"staging/abc.pdf","page_count":1,"copies":1,"page_range":"all","color_mode":"color","paper_size":"A4","printer_name":"default","status":"done","error_message":null,"created_at":"2026-01-01T00:00:00+00:00","updated_at":"2026-01-01T00:00:02+00:00","file_available":true}]}
```

### `GET /api/jobs/{job_id}`

Requires `X-Print-Pin`. Returns `200` with one full job object, or `404` with
`{"detail":"Job not found"}`.

### `POST /api/jobs/{job_id}/retry`

Requires `X-Print-Pin`. A retry clears `error_message`, changes `status` to
`queued`, and updates `updated_at`. Returns `200` with the updated full job
object. Returns `404` for an unknown ID and `409` if the job is currently
`printing` or its normalized PDF is unavailable.

### `DELETE /api/jobs/{job_id}`

Requires `X-Print-Pin`. Deletes the job and its normalized staged PDF. Returns
`200`:

```json
{"deleted":true,"id":1}
```

Returns `404` for an unknown ID and `409` if the job is currently `printing`.

## Phase 4 Retention and Runtime Settings

`.env` is loaded at startup. `PRINT_PIN` sets the shared API PIN, `DRY_RUN`
controls simulated versus physical printing, and `FILE_RETENTION_MINUTES`
controls how long terminal jobs retain their normalized PDF. The default
retention is 30 minutes; `0` purges files immediately after processing. Job
history remains in SQLite after file cleanup, with
`normalized_pdf_path` set to the empty string. `GET /api/jobs` and
`GET /api/jobs/{job_id}` report that state as `"file_available": false`.

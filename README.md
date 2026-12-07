# PrintNow print-request portal

PrintNow lets customers send PDF and image files to your printer, but nothing
prints until you approve it. Images are converted to PDF and approved jobs are
printed silently with SumatraPDF. The API and web pages run on the PC; a
Cloudflare Tunnel or Tailscale Funnel provides remote access while the PC is
running.

| Who | Where | What |
| --- | --- | --- |
| Customers | `/` | Upload a file, get a tracking code, watch it move from *waiting for approval* to *ready* |
| You (owner) | `/admin` | Enter your PIN, preview each request, then **Approve & Print** or **Reject** with a reason |
| You (owner) | `owner_app/` | The same approval flow as a Flutter phone app (see `owner_app/README.md`) |

## Double-sided printing without a duplex printer

Customers can choose **Double-sided** (long or short edge). PrintNow prints all
the fronts, then pauses with a **Flip needed** prompt on `/admin` and in the
app. You reload the printed stack and tap **Backs ready**, and it prints the
backs. Other approved jobs wait meanwhile, so nothing prints onto your
half-done stack.

Before the first double-sided job, run the one-time **calibration** (the
Double-sided tab on `/admin`, or Settings → Calibrate printer in the app). It
works out whether your printer needs the backs reversed or rotated.

You can also **edit** any pending request before approving it (copies, color,
sides, paper, pages) and add a message. The customer's tracking page shows what
changed.

**Pages per sheet and print preview:** customers can print 1, 2 or 4 pages on
each side of the paper. After choosing a file, they see a live preview of
every sheet, like a browser's print dialog, with the total sheet count. It
reflects pages per sheet, page range, B&W, paper size and double-sided. The
owner gets the same preview (Preview PDF on `/admin`; As printed / Original in
the app) and can change pages per sheet with Edit. The preview uses pdf.js
(Apache-2.0), stored in `static/vendor/pdfjs`, so it needs no internet access.

**Several files per request and pricing:** customers can add up to 5 files
(PDF, Word, JPG or PNG) to one request, each with its own settings. The form
shows one file at a time with numbered tabs, and an order summary shows each
file's price and the total next to the Send button. Prices are per sheet: B&W
RM0.20 (1 side) / RM0.30 (2 sides), color RM0.50 / RM0.80, and COD is free.
Change them in `.env`. On `/admin` and in the app, each request is one card
with its files, prices and **Approve all & Print**.

**Word files** need Microsoft Word or LibreOffice on this PC. After updating,
run `pip install -r requirements.txt` once (it adds `pywin32`, which lets
PrintNow use Word). Without either program, Word uploads are refused with a
message asking for a PDF.

**After updating PrintNow, always run `start.bat` again.** It now stops the old
server for you. If the page says the print station is "running an older version",
or the owner app shows the same banner, an old "Remote Print Server" window is
still running the previous code; close it and run `start.bat` again.

The full API and status lifecycle are in `SPEC.md`.

## First-time setup

1. Install Python, then optionally create a virtual environment with
   `python -m venv .venv`.
2. Copy `.env.example` to `.env`. Set `PRINT_PIN` to a strong private PIN. Keep
   the PIN secret. `DRY_RUN=false` prints on the physical printer; set it to
   `true` to simulate jobs instead.
3. Place the 64-bit portable executable at `bin\SumatraPDF.exe`.
4. Install dependencies with `pip install -r requirements.txt` (activate `.venv`
   first if you created one).

## Start the server and a quick tunnel

Run `start.bat`. It starts the print server in a minimized window and keeps the
tunnel in the visible console. `cloudflared` must be installed and available on
`PATH`. The generated `https://*.trycloudflare.com` address is temporary and
changes when the tunnel restarts. Anyone with the address can **submit
requests** at `/` (they still need your approval to print, and uploads are
rate-limited per IP). `/admin` and every owner API need your `PRINT_PIN`, so use
a strong one. Quick Tunnels are intended for
testing and do not require an account or domain. [Cloudflare Quick Tunnel docs](https://developers.cloudflare.com/tunnel/get-started/quick-tunnels/)

For a stable Cloudflare hostname, create a named Tunnel in a Cloudflare account
and publish a hostname for a domain managed by Cloudflare. Named tunnels keep
the tunnel identity, while publishing requires your domain. [Cloudflare Tunnel setup](https://developers.cloudflare.com/tunnel/get-started/)

Alternatively, use Tailscale Funnel for an HTTPS hostname under your tailnet's
`ts.net` domain. Funnel is available on all Tailscale plans, subject to its
setup requirements and limits; configure it with the Tailscale CLI and keep
the device online. [Tailscale Funnel docs](https://tailscale.com/docs/features/tailscale-funnel)

## Keep the printer available

Set Windows Power & Sleep settings to **Never** while you are away so the PC
does not suspend the server or tunnel. Leave both the minimized server window
and the tunnel console running. Completed, failed and rejected PDFs are retained
in `staging/` for `FILE_RETENTION_MINUTES` (30 by default), then removed while
their job history remains visible. Set the value to `0` to remove files
immediately after printing. Requests nobody approves are auto-rejected after
`PENDING_RETENTION_HOURS` (24 by default) so customers are not left waiting.

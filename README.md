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

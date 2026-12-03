# PrintNow local print server

PrintNow accepts PDF and image uploads, converts images to PDF, and sends jobs
to the Windows default printer. The API and mobile web UI run on the PC; a
Cloudflare Tunnel or Tailscale Funnel can provide remote access while the PC is
running.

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
changes when the tunnel restarts. Anyone who has that address can reach the PIN
screen, so share it only with people you trust. Quick Tunnels are intended for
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
and the tunnel console running. Completed and failed PDFs are retained in
`staging/` for `FILE_RETENTION_MINUTES` (30 by default), then removed while their
job history remains visible. Set the value to `0` to remove files immediately
after printing.

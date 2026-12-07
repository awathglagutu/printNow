"""PrintNow controller: one window to start/stop the print server and tunnel.

Run it with controller.bat. It serves a small page on http://127.0.0.1:8099
(this computer only) and opens it in its own app window. From there you can:
  * Start  - checks the setup, starts the print server, then the cloudflared tunnel
  * Stop   - stops both
  * Toggle dry run (DRY_RUN in .env); a running server restarts, the tunnel link stays
  * Copy the current tunnel link and the WhatsApp message built from mesej_template.txt

Closing the controller's console window stops the server and the tunnel too.
Uses only the standard library (plus pywin32 when available, to tie the child
processes to this one).
"""
from __future__ import annotations

import json
import os
import re
import shlex
import shutil
import subprocess
import sys
import threading
import time
import urllib.request
import webbrowser
from collections import deque
from http import HTTPStatus
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

BASE_DIR = Path(__file__).resolve().parent
ENV_PATH = BASE_DIR / ".env"
ENV_EXAMPLE = BASE_DIR / ".env.example"
TEMPLATE_PATH = BASE_DIR / "mesej_template.txt"
MESSAGE_PATH = BASE_DIR / "mesej_promosi.txt"
PAGE_PATH = BASE_DIR / "controller" / "controller.html"
STYLES_PATH = BASE_DIR / "static" / "styles.css"

HOST = "127.0.0.1"
PORT = 8099
ORIGIN = f"http://{HOST}:{PORT}"
SERVER_HEALTH = "http://127.0.0.1:8000/api/health"
DEFAULT_TUNNEL = "cloudflared tunnel --url http://127.0.0.1:8000"
URL_RE = re.compile(r"https://[a-z0-9-]+\.trycloudflare\.com")
NO_WINDOW = getattr(subprocess, "CREATE_NO_WINDOW", 0)
IS_WINDOWS = os.name == "nt"


# ---------------------------------------------------------------- .env helpers
def read_env() -> dict[str, str]:
    values: dict[str, str] = {}
    if ENV_PATH.exists():
        for line in ENV_PATH.read_text(encoding="utf-8", errors="replace").splitlines():
            line = line.strip()
            if line and not line.startswith("#") and "=" in line:
                key, value = line.split("=", 1)
                values[key.strip()] = value.strip()
    return values


def set_env_value(key: str, value: str) -> None:
    """Change one KEY=value line in .env, keeping every other line as it is."""
    text = ENV_PATH.read_text(encoding="utf-8", errors="replace") if ENV_PATH.exists() else ""
    newline = "\r\n" if "\r\n" in text else "\n"
    lines = text.splitlines()
    for i, line in enumerate(lines):
        if line.strip().startswith(f"{key}="):
            lines[i] = f"{key}={value}"
            break
    else:
        lines.append(f"{key}={value}")
    ENV_PATH.write_text(newline.join(lines) + newline, encoding="utf-8", newline="")


def dry_run_enabled() -> bool:
    return read_env().get("DRY_RUN", "true").lower() == "true"


def ui_theme() -> str:
    return "dark" if read_env().get("UI_THEME", "light").lower() == "dark" else "light"


# ------------------------------------------------------------ child processes
class JobObject:
    """Windows job object: children are killed if the controller dies."""

    def __init__(self) -> None:
        self.handle = None
        if not IS_WINDOWS:
            return
        try:
            import win32api  # noqa: F401  (pywin32)
            import win32job

            self.handle = win32job.CreateJobObject(None, "")
            info = win32job.QueryInformationJobObject(self.handle, win32job.JobObjectExtendedLimitInformation)
            info["BasicLimitInformation"]["LimitFlags"] |= win32job.JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE
            win32job.SetInformationJobObject(self.handle, win32job.JobObjectExtendedLimitInformation, info)
        except Exception:
            self.handle = None

    def add(self, proc: subprocess.Popen) -> None:
        if self.handle is None:
            return
        try:
            import win32api
            import win32con
            import win32job

            h = win32api.OpenProcess(win32con.PROCESS_ALL_ACCESS, False, proc.pid)
            win32job.AssignProcessToJobObject(self.handle, h)
        except Exception:
            pass


def kill_tree(proc: subprocess.Popen | None) -> None:
    if proc is None or proc.poll() is not None:
        return
    if IS_WINDOWS:
        subprocess.run(["taskkill", "/PID", str(proc.pid), "/T", "/F"],
                       capture_output=True, creationflags=NO_WINDOW)
    else:
        proc.terminate()
    try:
        proc.wait(timeout=5)
    except subprocess.TimeoutExpired:
        proc.kill()


def free_port_8000() -> str | None:
    """Stop an old PrintNow (python) server on port 8000. Returns an error text or None."""
    if not IS_WINDOWS:
        return None
    script = (
        "try { $found = @(Get-NetTCPConnection -LocalPort 8000 -State Listen -ErrorAction Stop) } catch { $found = @() }; "
        "foreach ($c in $found) { $p = Get-Process -Id $c.OwningProcess -ErrorAction SilentlyContinue; "
        "if ($p -and $p.ProcessName -like 'python*') { Stop-Process -Id $p.Id -Force; Start-Sleep -Seconds 1 } "
        "elseif ($p) { Write-Output ('Port 8000 is used by ' + $p.ProcessName + ' (PID ' + $p.Id + '). Close that program, then press Start again.'); exit 1 } }; exit 0"
    )
    result = subprocess.run(["powershell", "-NoProfile", "-Command", script],
                            capture_output=True, text=True, creationflags=NO_WINDOW)
    if result.returncode != 0:
        return (result.stdout or result.stderr).strip() or "Could not free port 8000."
    return None


def server_health() -> dict | None:
    try:
        with urllib.request.urlopen(SERVER_HEALTH, timeout=2) as resp:
            return json.loads(resp.read().decode("utf-8"))
    except Exception:
        return None


# ------------------------------------------------------------------ controller
class Controller:
    def __init__(self) -> None:
        self.lock = threading.RLock()
        self.job = JobObject()
        self.server: subprocess.Popen | None = None
        self.tunnel: subprocess.Popen | None = None
        self.state = "stopped"  # stopped | starting | running | stopping | error
        self.detail = ""
        self.tunnel_url = ""
        self.version = ""
        self.started_at: float | None = None
        self.log: deque[str] = deque(maxlen=300)
        self.busy = False
        self.write_message()

    # ---- logging / message
    def add_log(self, source: str, line: str) -> None:
        line = line.rstrip()
        if line:
            self.log.append(f"{time.strftime('%H:%M:%S')} [{source}] {line}")

    def message_text(self) -> str:
        link = self.tunnel_url or "(link belum siap - tekan Start dulu)"
        try:
            template = TEMPLATE_PATH.read_text(encoding="utf-8-sig")
        except OSError:
            template = "Buka link: {LINK}\n"
        return template.replace("{LINK}", link).replace("\r\n", "\n")

    def write_message(self) -> None:
        try:
            MESSAGE_PATH.write_text(self.message_text().replace("\n", "\r\n"), encoding="utf-8-sig", newline="")
        except OSError:
            pass

    # ---- readers
    def _pump(self, proc: subprocess.Popen, source: str) -> None:
        assert proc.stdout is not None
        for raw in proc.stdout:
            line = raw.decode("utf-8", errors="replace")
            self.add_log(source, line)
            if source == "tunnel" and not self.tunnel_url:
                match = URL_RE.search(line)
                if match:
                    with self.lock:
                        self.tunnel_url = match.group(0)
                        self.write_message()
                        self.add_log("controller", f"Tunnel link ready: {self.tunnel_url}")

    def _spawn(self, args: list[str], source: str) -> subprocess.Popen:
        env = dict(os.environ, PYTHONUNBUFFERED="1", PYTHONIOENCODING="utf-8")
        proc = subprocess.Popen(args, cwd=BASE_DIR, env=env, stdout=subprocess.PIPE,
                                stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL,
                                creationflags=NO_WINDOW)
        self.job.add(proc)
        threading.Thread(target=self._pump, args=(proc, source), daemon=True).start()
        return proc

    # ---- checks
    def preflight(self) -> str | None:
        if not ENV_PATH.exists():
            if not ENV_EXAMPLE.exists():
                return "Missing .env and .env.example."
            shutil.copyfile(ENV_EXAMPLE, ENV_PATH)
            return "Created .env from .env.example. Open .env, set a strong PRINT_PIN, then press Start again."
        if not (BASE_DIR / "bin" / "SumatraPDF.exe").exists():
            return r"Missing bin\SumatraPDF.exe. Add the portable SumatraPDF executable, then press Start again."
        pin = read_env().get("PRINT_PIN")
        if not pin:
            return ".env must define PRINT_PIN before starting the tunnel."
        if pin in ("change-this-to-a-strong-pin", "123456"):
            return "Replace the sample PRINT_PIN in .env with your own PIN, then press Start again."
        if not shutil.which(self.tunnel_args()[0]):
            return "cloudflared was not found. Install it (winget install Cloudflare.cloudflared), then press Start again."
        return None

    def tunnel_args(self) -> list[str]:
        command = read_env().get("TUNNEL_COMMAND") or DEFAULT_TUNNEL
        return shlex.split(command, posix=not IS_WINDOWS)

    # ---- server
    def _start_server(self) -> str | None:
        error = free_port_8000()
        if error:
            return error
        self.add_log("controller", "Starting the print server...")
        self.server = self._spawn([sys.executable, "-u", "main.py"], "server")
        for _ in range(60):
            health = server_health()
            if health:
                self.version = str(health.get("version", ""))
                mode = "DRY RUN (simulated)" if health.get("dry_run") else "printing for real"
                self.add_log("controller", f"Print server running (version {self.version}, {mode}).")
                return None
            if self.server.poll() is not None:
                return "The print server stopped while starting. See the log below."
            time.sleep(0.5)
        return "The print server did not answer in 30 seconds. See the log below."

    def _stop_server(self) -> None:
        kill_tree(self.server)
        self.server = None

    # ---- public actions (each runs in a background thread)
    def start(self) -> None:
        with self.lock:
            if self.busy or self.state in ("running", "starting"):
                return
            self.busy = True
            self.state, self.detail = "starting", "Checking setup..."
        try:
            error = self.preflight()
            if error:
                self._fail(error)
                return
            self.detail = "Starting the print server..."
            error = self._start_server()
            if error:
                self._stop_server()
                self._fail(error)
                return
            self.detail = "Opening the tunnel..."
            self.tunnel_url = ""
            self.write_message()
            self.add_log("controller", "Starting the cloudflared tunnel...")
            self.tunnel = self._spawn(self.tunnel_args(), "tunnel")
            for _ in range(60):
                if self.tunnel_url or self.tunnel.poll() is not None:
                    break
                time.sleep(0.5)
            if self.tunnel.poll() is not None:
                self._stop_server()
                self._fail("The tunnel stopped while starting. See the log below.")
                return
            with self.lock:
                self.state = "running"
                self.started_at = time.time()
                self.detail = "" if self.tunnel_url else "Tunnel running. Waiting for the public link..."
        finally:
            self.busy = False

    def stop(self) -> None:
        with self.lock:
            if self.busy:
                return
            self.busy = True
            self.state, self.detail = "stopping", "Stopping..."
        try:
            self.add_log("controller", "Stopping the tunnel and print server...")
            kill_tree(self.tunnel)
            self.tunnel = None
            self._stop_server()
            self.tunnel_url = ""
            self.started_at = None
            self.write_message()
            self.state, self.detail = "stopped", ""
            self.add_log("controller", "Stopped.")
        finally:
            self.busy = False

    def set_dry_run(self, on: bool) -> None:
        set_env_value("DRY_RUN", "true" if on else "false")
        self.add_log("controller", f"Dry run turned {'ON' if on else 'OFF'}.")
        if self.state != "running":
            return
        with self.lock:
            if self.busy:
                return
            self.busy = True
            self.state, self.detail = "starting", "Restarting the print server..."
        try:
            # Only the server restarts; the tunnel (and its link) keeps running.
            self._stop_server()
            error = self._start_server()
            if error:
                self._fail(error)
                return
            self.state, self.detail = "running", ""
        finally:
            self.busy = False

    def set_theme(self, dark: bool) -> None:
        # The print server reads UI_THEME on every request: no restart needed.
        set_env_value("UI_THEME", "dark" if dark else "light")
        self.add_log("controller", f"Customer page theme: {'dark' if dark else 'light'}.")

    def _fail(self, message: str) -> None:
        self.add_log("controller", message)
        with self.lock:
            self.state, self.detail = "error", message

    def watch(self) -> None:
        """Notice when the server or tunnel exits on its own."""
        while True:
            time.sleep(1.5)
            if self.busy or self.state != "running":
                continue
            if self.server is not None and self.server.poll() is not None:
                kill_tree(self.tunnel)
                self.tunnel = None
                self.tunnel_url = ""
                self.write_message()
                self._fail("The print server stopped unexpectedly. See the log below, then press Start.")
            elif self.tunnel is not None and self.tunnel.poll() is not None:
                self._stop_server()
                self.tunnel_url = ""
                self.write_message()
                self._fail("The tunnel stopped unexpectedly (internet down?). Press Start to try again.")

    def snapshot(self) -> dict:
        return {
            "state": self.state,
            "detail": self.detail,
            "busy": self.busy,
            "tunnel_url": self.tunnel_url,
            "dry_run": dry_run_enabled(),
            "theme": ui_theme(),
            "version": self.version,
            "started_at": self.started_at,
            "message": self.message_text(),
            "log": list(self.log)[-120:],
        }

    def shutdown(self) -> None:
        kill_tree(self.tunnel)
        kill_tree(self.server)


CONTROLLER = Controller()


# ------------------------------------------------------------------ web server
class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args) -> None:  # keep the console quiet
        pass

    def _send(self, status: int, body: bytes, content_type: str) -> None:
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def _json(self, data: dict, status: int = 200) -> None:
        self._send(status, json.dumps(data).encode("utf-8"), "application/json")

    def do_GET(self) -> None:
        if self.path in ("/", "/index.html"):
            page = PAGE_PATH.read_text(encoding="utf-8").replace('data-theme="light"', f'data-theme="{ui_theme()}"', 1)
            self._send(200, page.encode("utf-8"), "text/html; charset=utf-8")
        elif self.path == "/styles.css":
            self._send(200, STYLES_PATH.read_bytes(), "text/css; charset=utf-8")
        elif self.path == "/api/state":
            self._json(CONTROLLER.snapshot())
        else:
            self._send(404, b"Not found", "text/plain")

    def do_POST(self) -> None:
        # Only this page may press the buttons (blocks other websites in the browser).
        origin = self.headers.get("Origin")
        if origin and origin != ORIGIN:
            self._json({"error": "forbidden"}, HTTPStatus.FORBIDDEN)
            return
        length = int(self.headers.get("Content-Length") or 0)
        try:
            body = json.loads(self.rfile.read(length) or b"{}")
        except ValueError:
            body = {}
        actions = {
            "/api/start": lambda: CONTROLLER.start(),
            "/api/stop": lambda: CONTROLLER.stop(),
            "/api/dry-run": lambda: CONTROLLER.set_dry_run(bool(body.get("on"))),
            "/api/theme": lambda: CONTROLLER.set_theme(bool(body.get("dark"))),
        }
        action = actions.get(self.path)
        if action is None:
            self._json({"error": "not found"}, HTTPStatus.NOT_FOUND)
            return
        threading.Thread(target=action, daemon=True).start()
        time.sleep(0.15)
        self._json(CONTROLLER.snapshot())


def open_window() -> None:
    """Open the controller in its own app-style window (Edge/Chrome), else the browser."""
    url = ORIGIN + "/"
    if IS_WINDOWS:
        candidates = [
            shutil.which("msedge"),
            os.path.expandvars(r"%ProgramFiles(x86)%\Microsoft\Edge\Application\msedge.exe"),
            os.path.expandvars(r"%ProgramFiles%\Microsoft\Edge\Application\msedge.exe"),
            os.path.expandvars(r"%ProgramFiles%\Google\Chrome\Application\chrome.exe"),
            os.path.expandvars(r"%LocalAppData%\Google\Chrome\Application\chrome.exe"),
        ]
        for exe in candidates:
            if exe and os.path.exists(exe):
                subprocess.Popen([exe, f"--app={url}", "--window-size=1000,860"])
                return
    webbrowser.open(url)


def main() -> None:
    try:
        httpd = ThreadingHTTPServer((HOST, PORT), Handler)
    except OSError:
        # Already running: just bring up another window.
        print("The controller is already running. Opening its window...")
        open_window()
        return
    threading.Thread(target=CONTROLLER.watch, daemon=True).start()
    print(f"PrintNow controller on {ORIGIN}")
    print("Keep this window open. Closing it stops the print server and the tunnel.")
    open_window()
    try:
        httpd.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        CONTROLLER.shutdown()


if __name__ == "__main__":
    main()

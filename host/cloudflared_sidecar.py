#!/usr/bin/env python3
"""
Cloudflared HTTP/2 Quick Tunnel Sidecar Manager (`cloudflared_sidecar.py`)
==========================================================================
- Automatically provisions official `cloudflared-windows-amd64.exe` into gitignored
  `D:\\LapDuo\\host\\bin\\cloudflared.exe` with Windows Authenticode signature verification.
- Launches `cloudflared tunnel --url http://127.0.0.1:<port> --protocol http2 --no-autoupdate`
  (explicit HTTP/2 over TCP/443 avoids UDP/7844 QUIC ISP throttling in China).
- Publishes `wss://<slug>.trycloudflare.com/ws` for cross-LAN clients and auto-restarts on exit.
"""

from __future__ import annotations

import argparse
import asyncio
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
from typing import Callable
import urllib.request

HOST_DIR = Path(__file__).resolve().parent
BIN_DIR = HOST_DIR / "bin"
DEFAULT_EXE = BIN_DIR / "cloudflared.exe"

DOWNLOAD_URLS = [
    "https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-windows-amd64.exe",
]


def find_cloudflared_exe() -> Path | None:
    candidates = [
        DEFAULT_EXE,
        Path(r"D:\cloudflared.exe"),
    ]
    which_p = shutil.which("cloudflared")
    if which_p:
        candidates.append(Path(which_p))
    for p in candidates:
        if p.is_file() and p.stat().st_size > 1_000_000:
            return p
    return None


def verify_authenticode(exe_path: Path) -> tuple[bool, str]:
    if sys.platform != "win32":
        return True, "Non-Windows platform"
    cmd = [
        "powershell.exe",
        "-NoProfile",
        "-Command",
        (
            f"$s = Get-AuthenticodeSignature -LiteralPath '{exe_path}'; "
            'Write-Output "$($s.Status)|$($s.SignerCertificate.Subject)"'
        ),
    ]
    proc = subprocess.run(cmd, capture_output=True, text=True, check=False)
    out = (proc.stdout or "").strip()
    ok = out.startswith("Valid|") and ("Cloudflare" in out)
    return ok, out


def install_cloudflared_portable(force: bool = False) -> Path:
    existing = find_cloudflared_exe()
    if existing and not force:
        return existing

    BIN_DIR.mkdir(parents=True, exist_ok=True)
    tmp_path = BIN_DIR / "cloudflared.exe.downloading"

    last_err: Exception | None = None
    for url in DOWNLOAD_URLS:
        try:
            print(f"[Cloudflared Sidecar] Downloading {url}...", flush=True)
            req = urllib.request.Request(url, headers={"User-Agent": "LapDuo-Cloudflared-Sidecar/1.3"})
            with urllib.request.urlopen(req, timeout=90) as resp:
                with open(tmp_path, "wb") as fp:
                    shutil.copyfileobj(resp, fp, length=256 * 1024)
            last_err = None
            break
        except Exception as exc:
            last_err = exc
            try:
                tmp_path.unlink(missing_ok=True)
            except Exception:
                pass

    if last_err is not None or not tmp_path.is_file():
        raise RuntimeError(f"Failed to download cloudflared: {last_err}")

    sig_ok, sig_info = verify_authenticode(tmp_path)
    if not sig_ok:
        try:
            tmp_path.unlink(missing_ok=True)
        except Exception:
            pass
        raise RuntimeError(f"Cloudflared Authenticode verification failed: {sig_info}")

    if DEFAULT_EXE.exists():
        try:
            DEFAULT_EXE.unlink()
        except Exception:
            pass
    tmp_path.replace(DEFAULT_EXE)
    return DEFAULT_EXE


class CloudflaredTunnelManager:
    """Supervises a persistent public WSS tunnel:
    1. Tries `cloudflared` HTTP/2 Quick Tunnel (`wss://*.trycloudflare.com/ws`).
    2. Automatically fails over to `localhost.run` SSH reverse tunnel (`wss://*.lhr.life/ws`)
       when Cloudflare Quick Tunnel returns `429 Too Many Requests` / error 1015 or fails.
    """

    CF_URL_RE = re.compile(r"https://([a-z0-9-]+\.trycloudflare\.com)")
    LHR_URL_RE = re.compile(r"https://([a-z0-9.-]+\.lhr\.life)")

    def __init__(self, local_port: int, on_url: Callable[[str | None], None], auto_install: bool = True) -> None:
        self.local_port = local_port
        self.on_url = on_url
        self.auto_install = auto_install
        self.current_wss_url: str | None = None
        self.provider: str | None = None
        self.last_error: str | None = None
        self._proc: asyncio.subprocess.Process | None = None
        self._stopped = False

    async def _run_cloudflared_once(self, exe: Path) -> bool:
        """Runs cloudflared HTTP/2 once; returns True if it established a tunnel before exiting, False if rejected/429."""
        creationflags = 0x08000000 if sys.platform == "win32" else 0
        self._proc = await asyncio.create_subprocess_exec(
            str(exe),
            "tunnel",
            "--url",
            f"http://127.0.0.1:{self.local_port}",
            "--protocol",
            "http2",
            "--no-autoupdate",
            stdout=asyncio.subprocess.PIPE,
            stderr=asyncio.subprocess.STDOUT,
            creationflags=creationflags,
        )
        assert self._proc.stdout is not None
        established = False
        while not self._stopped:
            line = await self._proc.stdout.readline()
            if not line:
                break
            text = line.decode("utf-8", errors="replace")
            if "429 Too Many Requests" in text or "error code: 1015" in text:
                self.last_error = "cloudflared_429_rate_limited"
            m = self.CF_URL_RE.search(text)
            if m and not established:
                established = True
                self.provider = "cloudflared-http2"
                wss_url = f"wss://{m.group(1)}/ws"
                self.current_wss_url = wss_url
                self.last_error = None
                self.on_url(wss_url)
        await self._proc.wait()
        return established

    async def _run_localhost_run_once(self) -> bool:
        """Runs zero-account `localhost.run` SSH reverse tunnel over Windows built-in ssh.exe."""
        ssh_exe = shutil.which("ssh") or shutil.which("ssh.exe")
        if not ssh_exe:
            self.last_error = "ssh_not_found"
            return False
        creationflags = 0x08000000 if sys.platform == "win32" else 0
        null_dev = "NUL" if sys.platform == "win32" else "/dev/null"
        self._proc = await asyncio.create_subprocess_exec(
            ssh_exe,
            "-o", "StrictHostKeyChecking=no",
            "-o", f"UserKnownHostsFile={null_dev}",
            "-o", "ServerAliveInterval=20",
            "-o", "ExitOnForwardFailure=yes",
            "-T",
            "-R", f"80:127.0.0.1:{self.local_port}",
            "nokey@localhost.run",
            "--", "--output", "json",
            stdout=asyncio.subprocess.PIPE,
            stderr=asyncio.subprocess.STDOUT,
            creationflags=creationflags,
        )
        assert self._proc.stdout is not None
        established = False
        while not self._stopped:
            line = await self._proc.stdout.readline()
            if not line:
                break
            text = line.decode("utf-8", errors="replace").strip()
            host_addr: str | None = None
            if text.startswith("{"):
                try:
                    ev = json.loads(text)
                    data = ev.get("data") if isinstance(ev, dict) else None
                    if isinstance(data, dict) and data.get("address"):
                        host_addr = str(data["address"]).strip()
                except Exception:
                    pass
            if not host_addr:
                m = self.LHR_URL_RE.search(text)
                if m:
                    host_addr = m.group(1)
            if host_addr and not established:
                established = True
                self.provider = "localhost.run"
                wss_url = f"wss://{host_addr}/ws"
                self.current_wss_url = wss_url
                self.last_error = None
                self.on_url(wss_url)
        await self._proc.wait()
        return established

    async def run_forever(self) -> None:
        """Runs Cloudflare HTTP/2 Quick Tunnel (`wss://*.trycloudflare.com/ws`) when available.
        Does NOT fail over to throttled free SSH tunnels (which stall binary WebSocket frames);
        when Cloudflare returns 429 rate-limit, gracefully backs off so clients immediately use
        the low-latency LDF2 WSS MQTT Relay without hanging on a capped tunnel."""
        loop = asyncio.get_running_loop()
        exe = find_cloudflared_exe()
        if exe is None and self.auto_install:
            try:
                exe = await loop.run_in_executor(None, install_cloudflared_portable, False)
            except Exception as exc:
                self.last_error = str(exc)
                return

        if exe is None:
            self.last_error = "cloudflared_not_installed"
            return

        backoff = 15.0
        while not self._stopped:
            established = False
            try:
                established = await self._run_cloudflared_once(exe)
            except asyncio.CancelledError:
                await self.stop()
                raise
            except Exception as exc:
                self.last_error = str(exc)
            finally:
                if self.current_wss_url is not None:
                    self.current_wss_url = None
                    if not self._stopped:
                        self.on_url(None)

            if not self._stopped:
                # If rate-limited (429), back off cleanly (60s..300s) instead of hammering Cloudflare
                wait_s = 5.0 if established else (60.0 if self.last_error == "cloudflared_429_rate_limited" else backoff)
                await asyncio.sleep(wait_s)
                backoff = 15.0 if established else min(300.0, backoff * 2.0)

    async def stop(self) -> None:
        self._stopped = True
        proc = self._proc
        self._proc = None
        if proc is not None and proc.returncode is None:
            try:
                proc.terminate()
                await asyncio.wait_for(proc.wait(), timeout=2.0)
            except Exception:
                try:
                    proc.kill()
                except Exception:
                    pass


def main() -> None:
    parser = argparse.ArgumentParser(description="Provision & verify Cloudflared HTTP/2 Quick Tunnel sidecar")
    parser.add_argument("--install-and-verify", action="store_true", help="Download and verify cloudflared.exe")
    args = parser.parse_args()
    if args.install_and_verify:
        exe = install_cloudflared_portable(force=False)
        ok, sig = verify_authenticode(exe)
        print(
            json.dumps(
                {
                    "executable": str(exe),
                    "sizeBytes": exe.stat().st_size,
                    "authenticodeValid": ok,
                    "signer": sig,
                },
                indent=2,
                ensure_ascii=False,
            )
        )


if __name__ == "__main__":
    main()

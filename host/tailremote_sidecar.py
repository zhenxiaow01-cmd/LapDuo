#!/usr/bin/env python3
"""
TailRemote 120fps Hardware HEVC/H264 Sidecar Manager (`tailremote_sidecar.py`)
==============================================================================
- Downloads official standalone `TailRemote-windows-x64.zip` (~0.69 MB) into gitignored
  `D:\\LapDuo\\host\\bin\\tailremote\\`, strictly verifying SHA-256 against `SHA256SUMS.txt`
  and Windows Authenticode digital signature.
- Starts `TailRemote.exe` in headless Direct Network (`:7444`) + Tailscale (`:7443`) mode
  and extracts the live tokenized Direct URL (`http://<lan_ip>:7444/t/<TOKEN>`) and hardware codecs.
"""

from __future__ import annotations

import argparse
import hashlib
import io
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import urllib.request
import zipfile

HOST_DIR = Path(__file__).resolve().parent
BIN_DIR = HOST_DIR / "bin" / "tailremote"

RELEASE_BASES = [
    "https://dl.tailremote.com/releases/latest",
    "https://github.com/LewisOrton/tailremote/releases/latest/download",
]
ZIP_NAME = "TailRemote-windows-x64.zip"


def _download_bytes(filename: str) -> bytes:
    last_err: Exception | None = None
    for base in RELEASE_BASES:
        url = f"{base}/{filename}"
        try:
            req = urllib.request.Request(url, headers={"User-Agent": "LapDuo-TailRemote-Sidecar/1.2"})
            with urllib.request.urlopen(req, timeout=30) as resp:
                return resp.read()
        except Exception as exc:
            last_err = exc
    raise RuntimeError(f"Failed to download {filename}: {last_err}")


def find_tailremote_exe() -> Path | None:
    candidates = [
        BIN_DIR / "TailRemote" / "TailRemote.exe",
        BIN_DIR / "TailRemote.exe",
    ]
    for p in candidates:
        if p.is_file():
            return p
    if BIN_DIR.is_dir():
        for found in BIN_DIR.rglob("TailRemote.exe"):
            return found
    which_p = shutil.which("tailremote")
    if which_p and os.path.isfile(which_p):
        return Path(which_p)
    return None


def verify_authenticode(exe_path: Path) -> tuple[bool, str]:
    if sys.platform != "win32":
        return True, "Non-Windows platform"
    cmd = [
        "powershell.exe",
        "-NoProfile",
        "-Command",
        f"$s = Get-AuthenticodeSignature -LiteralPath '{exe_path}'; Write-Output \"$($s.Status)|$($s.SignerCertificate.Subject)\"",
    ]
    proc = subprocess.run(cmd, capture_output=True, text=True, check=False)
    out = proc.stdout.strip()
    return out.startswith("Valid|"), out


def install_tailremote_portable(force: bool = False) -> Path:
    existing = find_tailremote_exe()
    if existing and not force:
        return existing

    print("[TailRemote Sidecar] Downloading SHA256SUMS.txt & TailRemote-windows-x64.zip...", flush=True)
    sums_text = _download_bytes("SHA256SUMS.txt").decode("utf-8", errors="replace")
    expected_sha256: str | None = None
    for line in sums_text.splitlines():
        parts = line.strip().split()
        if len(parts) >= 2 and parts[1].lstrip("*") == ZIP_NAME:
            expected_sha256 = parts[0].lower()
            break
    if not expected_sha256:
        sha_single = _download_bytes(f"{ZIP_NAME}.sha256").decode("utf-8", errors="replace").strip().split()[0]
        expected_sha256 = sha_single.lower()

    zip_bytes = _download_bytes(ZIP_NAME)
    actual_sha256 = hashlib.sha256(zip_bytes).hexdigest().lower()
    if actual_sha256 != expected_sha256:
        raise RuntimeError(f"SHA-256 mismatch for {ZIP_NAME}: expected {expected_sha256}, got {actual_sha256}")

    if BIN_DIR.exists():
        shutil.rmtree(BIN_DIR, ignore_errors=True)
    BIN_DIR.mkdir(parents=True, exist_ok=True)

    with zipfile.ZipFile(io.BytesIO(zip_bytes)) as zf:
        zf.extractall(BIN_DIR)

    exe = find_tailremote_exe()
    if not exe:
        raise RuntimeError(f"TailRemote.exe not found inside extracted {BIN_DIR}")

    sig_ok, sig_info = verify_authenticode(exe)
    if not sig_ok:
        shutil.rmtree(BIN_DIR, ignore_errors=True)
        raise RuntimeError(f"Authenticode signature verification failed: {sig_info}")
    return exe


def redact_url_secret(text: str | None) -> str | None:
    if not text:
        return text
    out = re.sub(r"(/t/)[A-Za-z0-9_-]+", r"\1<REDACTED>", text)
    out = re.sub(r"(token=)[^&\s]+", r"\1<REDACTED>", out)
    return out


def ensure_started_and_get_endpoints(lan_ip: str, direct_port: int = 7444, auto_install: bool = True) -> dict:
    exe = find_tailremote_exe()
    if exe is None and auto_install:
        try:
            exe = install_tailremote_portable(force=False)
        except Exception as exc:
            return {"active": False, "directUrl": None, "tailscaleUrl": None, "codecs": "", "error": str(exc)}

    if exe is None:
        return {"active": False, "directUrl": None, "tailscaleUrl": None, "codecs": "", "error": "not_installed"}

    def run_cli(*cli_args: str, timeout: int = 12) -> str:
        proc = subprocess.run(
            [str(exe), *cli_args],
            capture_output=True,
            text=True,
            encoding="utf-8",
            errors="replace",
            timeout=timeout,
            creationflags=0x08000000 if sys.platform == "win32" else 0,
        )
        return (proc.stdout or "") + ("\n" + proc.stderr if proc.stderr else "")

    try:
        run_cli("start", "--headless", timeout=12)
        run_cli("direct", "on", "--port", str(direct_port), timeout=8)
        status_out = run_cli("status", timeout=8)
    except Exception as exc:
        return {"active": False, "directUrl": None, "tailscaleUrl": None, "codecs": "", "error": str(exc)}

    urls = re.findall(r"https?://[^\s)\"'>]+", status_out)
    direct_url: str | None = None
    tailscale_url: str | None = None
    for u in urls:
        if ".ts.net" in u:
            tailscale_url = u
        elif f":{direct_port}" in u or "/t/" in u or "token=" in u:
            direct_url = u

    if direct_url and lan_ip and lan_ip != "127.0.0.1":
        direct_url = re.sub(r"(https?://)([^:/]+)(:\d+)", rf"\g<1>{lan_ip}\g<3>", direct_url, count=1)

    m_inline = re.search(r"codecs=([A-Za-z0-9,._-]+)", status_out, re.IGNORECASE)
    m_line = re.search(r"Codecs?:\s*([^\r\n]+)", status_out, re.IGNORECASE)
    if m_inline:
        codecs = m_inline.group(1).strip()
    elif m_line:
        codecs = m_line.group(1).strip()
    else:
        codecs = "HEVC/H264"

    return {
        "active": bool(direct_url or tailscale_url),
        "directUrl": direct_url,
        "tailscaleUrl": tailscale_url,
        "codecs": codecs,
    }


def main() -> None:
    parser = argparse.ArgumentParser(description="Install & start TailRemote 120fps WebRTC sidecar")
    parser.add_argument("--install-and-verify", action="store_true", help="Download, verify, start, and print redacted status")
    parser.add_argument("--lan-ip", default="127.0.0.1", help="LAN IP for Direct URL formatting")
    args = parser.parse_args()

    if args.install_and_verify:
        exe = install_tailremote_portable(force=False)
        info = ensure_started_and_get_endpoints(lan_ip=args.lan_ip, direct_port=7444, auto_install=False)
        safe = {
            "executable": str(exe),
            "active": info["active"],
            "directUrl": redact_url_secret(info.get("directUrl")),
            "tailscaleUrl": redact_url_secret(info.get("tailscaleUrl")),
            "codecs": info.get("codecs"),
        }
        print(json.dumps(safe, indent=2, ensure_ascii=False))


if __name__ == "__main__":
    main()

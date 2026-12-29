#!/usr/bin/env python3
"""
LapDuo 7x24 Silent Background Watchdog (`lapduo_watchdog.py`)
=============================================================
- Enforces single-instance execution via a Win32 Named Mutex (`Local\\LapDuoHostWatchdogV1`).
- Runs `lapduo_host.py` completely windowless (`CREATE_NO_WINDOW`) via `pythonw.exe`.
- Automatically restarts `lapduo_host.py` within 3 seconds if it ever exits or hangs.
- Rotates `D:\\LapDuo\\host\\lapduo_host.log` when it exceeds 2 MB.
"""

from __future__ import annotations

import ctypes
import json
from pathlib import Path
import subprocess
import sys
import time
import urllib.request

HOST_DIR = Path(__file__).resolve().parent
HOST_SCRIPT = HOST_DIR / "lapduo_host.py"
LOG_FILE = HOST_DIR / "lapduo_host.log"
MAX_LOG_BYTES = 2 * 1024 * 1024

CREATE_NO_WINDOW = 0x08000000
ERROR_ALREADY_EXISTS = 183


def acquire_single_instance_mutex():
    if sys.platform != "win32":
        return True
    kernel32 = ctypes.windll.kernel32
    handle = kernel32.CreateMutexW(None, True, "Local\\LapDuoHostWatchdogV1")
    if not handle:
        return False
    if kernel32.GetLastError() == ERROR_ALREADY_EXISTS:
        kernel32.CloseHandle(handle)
        return False
    return handle


def resolve_pythonw() -> str:
    py_dir = Path(sys.executable).resolve().parent
    pyw = py_dir / "pythonw.exe"
    if pyw.is_file():
        return str(pyw)
    fallback = Path(r"D:\Python312\pythonw.exe")
    if fallback.is_file():
        return str(fallback)
    return sys.executable


def rotate_log_if_needed() -> None:
    try:
        if LOG_FILE.is_file() and LOG_FILE.stat().st_size > MAX_LOG_BYTES:
            old = HOST_DIR / "lapduo_host.log.old"
            if old.is_file():
                old.unlink(missing_ok=True)
            LOG_FILE.replace(old)
    except Exception:
        pass


def append_watchdog_log(msg: str) -> None:
    try:
        ts = time.strftime("%Y-%m-%d %H:%M:%S")
        with open(LOG_FILE, "a", encoding="utf-8") as fp:
            fp.write(f"[{ts}] [Watchdog] {msg}\n")
    except Exception:
        pass


def probe_host_alive() -> bool:
    try:
        with urllib.request.urlopen("http://127.0.0.1:9480/api/status", timeout=3.0) as resp:
            data = json.loads(resp.read().decode("utf-8"))
            return bool(data.get("ok"))
    except Exception:
        return False


def main() -> int:
    mutex = acquire_single_instance_mutex()
    if not mutex:
        return 0

    py_exe = resolve_pythonw()
    append_watchdog_log(f"Watchdog started (python={py_exe})")

    while True:
        rotate_log_if_needed()
        # If another manual lapduo_host.py instance is already bound and healthy, wait quietly instead of fighting port 9480
        if probe_host_alive():
            time.sleep(15.0)
            continue

        append_watchdog_log("Starting lapduo_host.py silently in background...")
        log_fp = open(LOG_FILE, "a", encoding="utf-8", buffering=1)
        proc: subprocess.Popen | None = None
        try:
            proc = subprocess.Popen(
                [py_exe, "-X", "utf8", str(HOST_SCRIPT)],
                cwd=str(HOST_DIR),
                stdout=log_fp,
                stderr=subprocess.STDOUT,
                creationflags=CREATE_NO_WINDOW if sys.platform == "win32" else 0,
            )
            # Grace period for initial startup + TailRemote check
            start_ts = time.monotonic()
            consecutive_health_fails = 0
            while proc.poll() is None:
                time.sleep(20.0)
                if (time.monotonic() - start_ts) < 25.0:
                    continue
                if probe_host_alive():
                    consecutive_health_fails = 0
                else:
                    consecutive_health_fails += 1
                    append_watchdog_log(f"Health probe failed ({consecutive_health_fails}/3)")
                    if consecutive_health_fails >= 3:
                        append_watchdog_log("Host unresponsive for 60s, terminating for clean restart...")
                        proc.terminate()
                        try:
                            proc.wait(timeout=5.0)
                        except Exception:
                            proc.kill()
                        break
            rc = proc.poll()
            append_watchdog_log(f"lapduo_host.py exited (code={rc}); restarting in 3s...")
        except Exception as exc:
            append_watchdog_log(f"Failed to run lapduo_host.py: {exc}; retrying in 5s...")
            time.sleep(2.0)
        finally:
            try:
                log_fp.close()
            except Exception:
                pass
        time.sleep(3.0)


if __name__ == "__main__":
    sys.exit(main())

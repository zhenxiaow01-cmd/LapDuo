#!/usr/bin/env python3
"""
Persistent local settings store for LapDuo Standalone Desktop Client.
Saved under `%APPDATA%\\LapDuoDesktop\\settings.json` so the portable `.exe` remembers
bound PCs and trusted device tokens across runs regardless of where the `.exe` is placed.
"""

from __future__ import annotations

import json
import os
from pathlib import Path
import time


def normalize_device_id(raw: str) -> str:
    return "".join(ch for ch in (raw or "") if ch.isdigit())[:9]


def format_device_id(raw: str) -> str:
    digits = normalize_device_id(raw)
    return " ".join(digits[i : i + 3] for i in range(0, len(digits), 3))


def get_settings_path() -> Path:
    appdata = os.environ.get("APPDATA")
    if appdata:
        base = Path(appdata) / "LapDuoDesktop"
    else:
        base = Path.home() / ".lapduo_desktop"
    base.mkdir(parents=True, exist_ok=True)
    return base / "settings.json"


class DesktopSettingsStore:
    def __init__(self, path: Path | None = None) -> None:
        self.path = path or get_settings_path()
        self.saved_hosts: list[dict] = []
        self.last_device_id: str = ""
        self.preferred_preset: str = "auto"
        self.load()

    def load(self) -> None:
        if not self.path.is_file():
            return
        try:
            data = json.loads(self.path.read_text(encoding="utf-8"))
            hosts = data.get("saved_hosts", [])
            if isinstance(hosts, list):
                self.saved_hosts = [h for h in hosts if isinstance(h, dict)]
            self.last_device_id = normalize_device_id(str(data.get("last_device_id", "")))
            preset = str(data.get("preferred_preset", "auto")).lower()
            if preset in ("auto", "smooth", "hd"):
                self.preferred_preset = preset
        except Exception:
            pass

    def save(self) -> None:
        self.path.parent.mkdir(parents=True, exist_ok=True)
        payload = {
            "last_device_id": self.last_device_id,
            "preferred_preset": self.preferred_preset,
            "saved_hosts": self.saved_hosts[:24],
        }
        self.path.write_text(json.dumps(payload, indent=2, ensure_ascii=False), encoding="utf-8")

    def upsert_host(self, entry: dict) -> None:
        code = normalize_device_id(str(entry.get("deviceCode", "")))
        host = str(entry.get("host", "")).strip()
        port = int(entry.get("port") or 9480)
        key = f"id:{code}" if len(code) == 9 else f"addr:{host}:{port}"

        now_ts = int(time.time())
        merged = {
            "key": key,
            "deviceCode": code,
            "hostName": str(entry.get("hostName") or (format_device_id(code) if code else host) or "Windows 主机"),
            "host": host,
            "port": port,
            "tailscaleHost": entry.get("tailscaleHost") or "",
            "publicWssUrl": entry.get("publicWssUrl") or "",
            "hevcDirectUrl": entry.get("hevcDirectUrl") or "",
            "hevcTailscaleUrl": entry.get("hevcTailscaleUrl") or "",
            "pin": str(entry.get("pin") or ""),
            "trustedDeviceToken": str(entry.get("trustedDeviceToken") or ""),
            "lastConnectedAt": now_ts,
        }

        existing_idx = next((i for i, h in enumerate(self.saved_hosts) if h.get("key") == key), None)
        if existing_idx is not None:
            old = self.saved_hosts.pop(existing_idx)
            if not merged["trustedDeviceToken"] and old.get("trustedDeviceToken"):
                merged["trustedDeviceToken"] = old["trustedDeviceToken"]
            if not merged["pin"] and old.get("pin"):
                merged["pin"] = old["pin"]
            if not merged["host"] and old.get("host"):
                merged["host"] = old["host"]
        self.saved_hosts.insert(0, merged)
        if len(code) == 9:
            self.last_device_id = code
        self.save()

    def remove_host(self, key: str) -> None:
        self.saved_hosts = [h for h in self.saved_hosts if h.get("key") != key]
        self.save()

    def find_host(self, device_code: str) -> dict | None:
        code = normalize_device_id(device_code)
        if len(code) != 9:
            return None
        for h in self.saved_hosts:
            if normalize_device_id(str(h.get("deviceCode", ""))) == code:
                return h
        return None

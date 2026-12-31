#!/usr/bin/env python3
"""
Persistent local configuration for LapDuo Windows Host (`host_config.json`).
Stores:
- Fixed 9-digit `device_id` (formatted as `XXX XXX XXX` in the UI, never changes across restarts)
- User-configurable `access_password` (long-term password, empty string allowed for zero-code access)
- Paired `trusted_token_hashes` (SHA-256 hashes of tokens issued to the user's own iPhone Duo)
"""

from __future__ import annotations

import hashlib
import hmac
import json
from pathlib import Path
import re
import secrets
from urllib.parse import urlparse

CONFIG_PATH = Path(__file__).resolve().parent / "host_config.json"


def normalize_bark_url(raw: str) -> str:
    """
    Normalize ANY user-pasted Bark snippet into `https://<host>/<device_key>`.
    Handles:
      - `curl -X GET 'https://api.day.app/KEY/这里改成你自己的推送内容'`
      - `https://api.day.app/KEY/title/body`
      - `https://api.day.app/KEY/`
      - bare device key `KEY`
    """
    text = (raw or "").strip()
    if not text:
        return ""
    # Extract the first http(s):// URL anywhere inside pasted text (e.g. `curl -X GET 'https://...'`)
    match = re.search(r"https?://[^\s'\"<>]+", text)
    if match:
        url_part = match.group(0).rstrip("',\";)")
        parsed = urlparse(url_part)
        if parsed.scheme in ("http", "https") and parsed.netloc:
            parts = [p for p in parsed.path.split("/") if p]
            if parts:
                return f"{parsed.scheme}://{parsed.netloc}/{parts[0]}"
        return ""
    if "://" not in text and " " not in text:
        clean_key = text.strip("/'\" ").split("/")[0]
        return f"https://api.day.app/{clean_key}" if len(clean_key) >= 6 else ""
    return ""


def format_device_id(raw: str) -> str:
    digits = "".join(ch for ch in raw if ch.isdigit())[:9]
    return " ".join(digits[i : i + 3] for i in range(0, len(digits), 3))


def generate_nine_digit_id() -> str:
    first = str(secrets.randbelow(9) + 1)
    rest = "".join(str(secrets.randbelow(10)) for _ in range(8))
    return first + rest


def hash_token(raw_token: str) -> str:
    return hashlib.sha256(raw_token.encode("utf-8")).hexdigest()


class HostSettings:
    def __init__(self, path: Path = CONFIG_PATH) -> None:
        self.path = path
        self.device_id: str = ""
        self.access_password: str = ""
        self.trusted_token_hashes: list[str] = []
        self.enable_public_tunnel: bool = True
        self.bark_push_url: str = ""
        self.load()

    def load(self) -> None:
        if self.path.is_file():
            try:
                data = json.loads(self.path.read_text(encoding="utf-8"))
                raw_id = "".join(ch for ch in str(data.get("device_id", "")) if ch.isdigit())
                if len(raw_id) == 9:
                    self.device_id = raw_id
                self.access_password = str(data.get("access_password", ""))
                hashes = data.get("trusted_token_hashes", [])
                if isinstance(hashes, list):
                    self.trusted_token_hashes = [str(x) for x in hashes if isinstance(x, str)]
                self.enable_public_tunnel = bool(data.get("enable_public_tunnel", True))
                self.bark_push_url = normalize_bark_url(str(data.get("bark_push_url", "")))
            except Exception:
                pass

        if len(self.device_id) != 9:
            self.device_id = generate_nine_digit_id()
            self.save()

    def save(self) -> None:
        payload = {
            "device_id": self.device_id,
            "access_password": self.access_password,
            "trusted_token_hashes": self.trusted_token_hashes[-32:],
            "enable_public_tunnel": self.enable_public_tunnel,
            "bark_push_url": self.bark_push_url,
        }
        self.path.write_text(json.dumps(payload, indent=2, ensure_ascii=False), encoding="utf-8")

    def verify_credentials(self, provided_password: str, provided_token: str) -> bool:
        if provided_token:
            th = hash_token(provided_token)
            for saved_hash in self.trusted_token_hashes:
                if hmac.compare_digest(th, saved_hash):
                    return True

        # Empty access_password means user explicitly opted into zero-code Device-ID connection
        if self.access_password == "":
            return True

        return hmac.compare_digest(provided_password, self.access_password)

    def issue_trusted_token(self) -> str:
        token = secrets.token_hex(24)
        th = hash_token(token)
        if th not in self.trusted_token_hashes:
            self.trusted_token_hashes.append(th)
            self.save()
        return token

    def update_password(self, new_password: str) -> None:
        self.access_password = new_password.strip()
        self.save()

    def update_bark_url(self, raw_url: str) -> str:
        self.bark_push_url = normalize_bark_url(raw_url)
        self.save()
        return self.bark_push_url

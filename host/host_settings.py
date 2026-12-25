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
import secrets

CONFIG_PATH = Path(__file__).resolve().parent / "host_config.json"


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

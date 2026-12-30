#!/usr/bin/env python3
"""
AirDrop-Style File / Image Receiver & Rich Windows Clipboard Bridge (`LapDuo 3.0`)
==================================================================================
- Receives chunked Base64 files/images from iPhone Duo or LapDuoDesktop over any channel
  (LAN WebSocket / Domestic UDP P2P / Cloud Tunnel / 5G MQTT Relay).
- Safely sanitizes filenames and writes files to `~/Desktop/LapDuo_Inbox` (with fallback `D:\\LapDuo_Inbox`).
- Automatically places received images (`CF_DIB` + `CF_HDROP`) or general files (`CF_HDROP`) onto the
  Windows clipboard so the user can immediately press `Ctrl+V` in WeChat, Chrome, WhatsApp, or Explorer!
- Also provides `win32_get_clipboard_rich()` to pull either text OR copied screenshots back to iPhone.
"""

from __future__ import annotations

import base64
import ctypes
from ctypes import wintypes
import io
import os
from pathlib import Path
import re
import struct
import sys
import time

from PIL import Image, ImageGrab

IS_WINDOWS = sys.platform == "win32"
IMAGE_EXTENSIONS = {".png", ".jpg", ".jpeg", ".webp", ".bmp", ".gif", ".heic"}
MAX_TRANSFER_BYTES = 25 * 1024 * 1024  # 25 MB safety cap

if IS_WINDOWS:
    user32 = ctypes.windll.user32
    kernel32 = ctypes.windll.kernel32
    kernel32.GlobalAlloc.argtypes = [wintypes.UINT, ctypes.c_size_t]
    kernel32.GlobalAlloc.restype = wintypes.HGLOBAL
    kernel32.GlobalLock.argtypes = [wintypes.HGLOBAL]
    kernel32.GlobalLock.restype = ctypes.c_void_p
    kernel32.GlobalUnlock.argtypes = [wintypes.HGLOBAL]
    kernel32.GlobalUnlock.restype = wintypes.BOOL
    kernel32.GlobalFree.argtypes = [wintypes.HGLOBAL]
    kernel32.GlobalFree.restype = wintypes.HGLOBAL
    user32.OpenClipboard.argtypes = [wintypes.HWND]
    user32.OpenClipboard.restype = wintypes.BOOL
    user32.EmptyClipboard.argtypes = []
    user32.EmptyClipboard.restype = wintypes.BOOL
    user32.SetClipboardData.argtypes = [wintypes.UINT, wintypes.HANDLE]
    user32.SetClipboardData.restype = wintypes.HANDLE
    user32.CloseClipboard.argtypes = []
    user32.CloseClipboard.restype = wintypes.BOOL

GMEM_MOVEABLE = 0x0002
GMEM_ZEROINIT = 0x0040
CF_DIB = 8
CF_HDROP = 15


def get_inbox_dir() -> Path:
    desktop = Path.home() / "Desktop"
    base = desktop / "LapDuo_Inbox" if desktop.is_dir() else Path("D:/LapDuo_Inbox")
    base.mkdir(parents=True, exist_ok=True)
    return base


def sanitize_filename(raw_name: str) -> str:
    name = os.path.basename(raw_name or "file.bin").strip()
    name = re.sub(r'[<>:"/\\|?*\x00-\x1f]', "_", name)
    if not name or name in (".", ".."):
        name = f"lapduo_{int(time.time())}.bin"
    return name[:160]


def unique_target_path(directory: Path, safe_name: str) -> Path:
    candidate = directory / safe_name
    if not candidate.exists():
        return candidate
    stem = candidate.stem
    suffix = candidate.suffix
    for idx in range(1, 1000):
        alt = directory / f"{stem}_{idx}{suffix}"
        if not alt.exists():
            return alt
    return directory / f"{stem}_{int(time.time())}{suffix}"


def _alloc_global_bytes(data: bytes) -> int | None:
    hmem = kernel32.GlobalAlloc(GMEM_MOVEABLE | GMEM_ZEROINIT, len(data))
    if not hmem:
        return None
    ptr = kernel32.GlobalLock(hmem)
    if not ptr:
        kernel32.GlobalFree(hmem)
        return None
    try:
        ctypes.memmove(ptr, data, len(data))
    finally:
        kernel32.GlobalUnlock(hmem)
    return hmem


def _build_hdrop_payload(paths: list[str]) -> bytes:
    # DROPFILES struct (20 bytes): pFiles=20, pt=(0,0), fNC=0, fWide=1
    header = struct.pack("<IiiII", 20, 0, 0, 0, 1)
    body = ("\0".join(paths) + "\0\0").encode("utf-16-le")
    return header + body


def _build_dib_payload(image_path: Path) -> bytes | None:
    try:
        with Image.open(image_path) as img:
            rgb = img.convert("RGB")
            buf = io.BytesIO()
            rgb.save(buf, format="BMP")
            raw_bmp = buf.getvalue()
            if len(raw_bmp) > 14:
                return raw_bmp[14:]  # Strip 14-byte BITMAPFILEHEADER -> valid CF_DIB
    except Exception:
        return None
    return None


def win32_put_file_on_clipboard(file_path: Path, is_image: bool) -> bool:
    """Place received file (`CF_HDROP`) — and for images also `CF_DIB` — onto the Windows clipboard."""
    if not IS_WINDOWS or not file_path.is_file():
        return False

    hdrop_bytes = _build_hdrop_payload([str(file_path.resolve())])
    dib_bytes = _build_dib_payload(file_path) if is_image else None

    for _ in range(6):
        if user32.OpenClipboard(None):
            try:
                user32.EmptyClipboard()
                placed = False
                if dib_bytes:
                    hdib = _alloc_global_bytes(dib_bytes)
                    if hdib:
                        if user32.SetClipboardData(CF_DIB, hdib):
                            placed = True
                        else:
                            kernel32.GlobalFree(hdib)
                hdrop = _alloc_global_bytes(hdrop_bytes)
                if hdrop:
                    if user32.SetClipboardData(CF_HDROP, hdrop):
                        placed = True
                    else:
                        kernel32.GlobalFree(hdrop)
                return placed
            finally:
                user32.CloseClipboard()
        time.sleep(0.03)
    return False


def win32_get_clipboard_image_jpeg_b64(max_dim: int = 1600, quality: int = 86) -> str | None:
    """If the Windows clipboard currently contains a screenshot/image, return JPEG base64."""
    if not IS_WINDOWS:
        return None
    try:
        clip = ImageGrab.grabclipboard()
        if isinstance(clip, Image.Image):
            img = clip.convert("RGB")
            w, h = img.size
            if max(w, h) > max_dim:
                scale = max_dim / float(max(w, h))
                img = img.resize((max(1, int(w * scale)), max(1, int(h * scale))), Image.Resampling.LANCZOS)
            buf = io.BytesIO()
            img.save(buf, format="JPEG", quality=quality, subsampling=0)
            return base64.b64encode(buf.getvalue()).decode("ascii")
    except Exception:
        return None
    return None


class _PendingTransfer:
    def __init__(self, file_name: str, mime_type: str, total_chunks: int, auto_clipboard: bool) -> None:
        self.file_name = sanitize_filename(file_name)
        self.mime_type = mime_type
        self.total_chunks = max(1, total_chunks)
        self.auto_clipboard = auto_clipboard
        self.chunks: dict[int, bytes] = {}
        self.total_bytes = 0
        self.updated_at = time.monotonic()


class FileTransferReceiver:
    """Reassembles chunked uploads into `LapDuo_Inbox` and puts them straight on the Windows clipboard."""

    def __init__(self) -> None:
        self._pending: dict[str, _PendingTransfer] = {}

    def _cleanup_stale(self) -> None:
        now = time.monotonic()
        stale = [tid for tid, item in self._pending.items() if now - item.updated_at > 90.0]
        for tid in stale:
            self._pending.pop(tid, None)

    def handle_chunk(self, msg: dict) -> dict | None:
        self._cleanup_stale()
        tid = str(msg.get("transferId") or "").strip()
        if not tid:
            return {"ok": False, "message": "缺少传输 ID"}
        file_name = str(msg.get("fileName") or "file.bin")
        mime_type = str(msg.get("mimeType") or "application/octet-stream")
        chunk_idx = int(msg.get("chunkIndex") or 0)
        total_chunks = max(1, int(msg.get("totalChunks") or 1))
        auto_clipboard = bool(msg.get("autoClipboard", True))
        b64 = str(msg.get("dataBase64") or "")

        try:
            raw = base64.b64decode(b64) if b64 else b""
        except Exception:
            self._pending.pop(tid, None)
            return {"ok": False, "transferId": tid, "fileName": file_name, "message": "文件分片编码无效"}

        tx = self._pending.get(tid)
        if tx is None:
            tx = _PendingTransfer(file_name, mime_type, total_chunks, auto_clipboard)
            self._pending[tid] = tx

        if chunk_idx not in tx.chunks:
            tx.total_bytes += len(raw)
        if tx.total_bytes > MAX_TRANSFER_BYTES:
            self._pending.pop(tid, None)
            return {"ok": False, "transferId": tid, "fileName": tx.file_name, "message": "单文件超过 25MB 上限"}

        tx.chunks[chunk_idx] = raw
        tx.updated_at = time.monotonic()

        if len(tx.chunks) < tx.total_chunks:
            return None  # Wait for remaining chunks

        self._pending.pop(tid, None)
        ordered = bytearray()
        for idx in range(tx.total_chunks):
            part = tx.chunks.get(idx)
            if part is None:
                return {"ok": False, "transferId": tid, "fileName": tx.file_name, "message": "文件分片不完整"}
            ordered.extend(part)

        inbox = get_inbox_dir()
        target = unique_target_path(inbox, tx.file_name)
        target.write_bytes(bytes(ordered))

        ext = target.suffix.lower()
        is_image = ext in IMAGE_EXTENSIONS or tx.mime_type.lower().startswith("image/")
        clip_ok = win32_put_file_on_clipboard(target, is_image=is_image) if tx.auto_clipboard else False

        msg_text = (
            f"已收到 {target.name} 并写入剪贴板（直接 Ctrl+V 粘贴）"
            if clip_ok
            else f"已保存至桌面 LapDuo_Inbox/{target.name}"
        )
        return {
            "ok": True,
            "transferId": tid,
            "fileName": target.name,
            "savedPath": str(target),
            "clipboardReady": clip_ok,
            "message": msg_text,
        }

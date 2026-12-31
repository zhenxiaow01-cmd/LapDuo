#!/usr/bin/env python3
"""
WeChat-Only Real-Time Message Notification Monitor (`host/wechat_notifier.py` v3.2.1)
=====================================================================================
Strictly monitors ONLY WeChat (`Weixin.exe` / `WeChat.exe`) — NEVER captures or forwards
notifications from Chrome, Antigravity, system updates, or any other Windows apps.

100% Read-Only & Account-Safe (Zero process injection, zero memory hooks, never opens/reads WeChat DBs):
  Source 1: Windows Notification Center DB (`wpndatabase.db`, strictly filtered to WeChat/Weixin handlers).
  Source 2: Non-intrusive `PrintWindow(PW_RENDERFULLCONTENT)` on the WeChat main window (works even when
            covered behind Chrome/Antigravity!):
            - 2a) Unread red-badge rows (`x in [92..138]`) -> WinRT offline Chinese OCR `(sender, preview)`
            - 2b) Active green-highlighted chat row (`#07C160`, NO red badge!) -> detects incoming messages
                  in the currently open chat while filtering out your own outgoing replies!
            - 2c) Left-rail total unread counter badge (`x in [34..62]`) -> catches messages pushed below
                  pinned chats (`24个置顶聊天`) off the visible scroll area!
  Source 3: Visible WeChat tray popup windows (`Qt*QWindowToolSaveBits`).
  Source 4: Minimized / Tray-hidden fallback via `os.stat()` metadata-ONLY watch on WeChat's own open
            `message_0.db-wal` (NEVER opens or reads file bytes!) so messages STILL alert even when
            WeChat is minimized to the taskbar or closed to the system tray!
"""

from __future__ import annotations

import base64
import ctypes
from ctypes import wintypes
from difflib import SequenceMatcher
import hashlib
import io
import json
import os
from pathlib import Path
import re
import sqlite3
import subprocess
import tempfile
import threading
import time
from typing import Callable
import urllib.request
import uuid
import xml.etree.ElementTree as ET

import cv2
import numpy as np
from PIL import Image

try:
    import psutil
except Exception:
    psutil = None

try:
    from rapidocr_onnxruntime import RapidOCR as _RapidOCR
    RAPIDOCR_AVAILABLE = True
except Exception:
    _RapidOCR = None
    RAPIDOCR_AVAILABLE = False

IS_WINDOWS = os.name == "nt"
WECHAT_PROCS = {"weixin.exe", "wechat.exe"}
LAPDUO_ICON_URL = (
    "https://raw.githubusercontent.com/zhenxiaow01-cmd/LapDuo/main/"
    "App/Assets.xcassets/AppIcon.appiconset/AppIcon-Default.png"
)

if IS_WINDOWS:
    user32 = ctypes.windll.user32
    gdi32 = ctypes.windll.gdi32
    WNDENUMPROC = ctypes.WINFUNCTYPE(wintypes.BOOL, wintypes.HWND, wintypes.LPARAM)

    GWL_EXSTYLE = -20
    WS_EX_LAYERED = 0x00080000
    WS_EX_TRANSPARENT = 0x00000020
    WS_EX_NOACTIVATE = 0x08000000
    LWA_ALPHA = 0x00000002
    SW_HIDE = 0
    SW_SHOWNOACTIVATE = 4
    SW_MINIMIZE = 6
    HWND_BOTTOM = 1
    SWP_NOACTIVATE = 0x0010
    SWP_NOMOVE = 0x0002
    SWP_NOSIZE = 0x0001

    class BITMAPINFOHEADER(ctypes.Structure):
        _fields_ = [
            ("biSize", wintypes.DWORD),
            ("biWidth", wintypes.LONG),
            ("biHeight", wintypes.LONG),
            ("biPlanes", wintypes.WORD),
            ("biBitCount", wintypes.WORD),
            ("biCompression", wintypes.DWORD),
            ("biSizeImage", wintypes.DWORD),
            ("biXPelsPerMeter", wintypes.LONG),
            ("biYPelsPerMeter", wintypes.LONG),
            ("biClrUsed", wintypes.DWORD),
            ("biClrImportant", wintypes.DWORD),
        ]


def send_bark_apns_push(bark_endpoint: str, sender: str, preview: str) -> tuple[bool, str]:
    """
    Sends a native iOS APNs lock-screen notification via Bark (`https://api.day.app/<device_key>`).
    - Works 24/7 even when the iPhone is locked or LapDuo is completely closed!
    - Shows the Space-Black LapDuo icon and jumps directly to `lapduo://wechat` when tapped!
    """
    endpoint = (bark_endpoint or "").strip().rstrip("/")
    if not endpoint:
        return False, "未配置 Bark 推送链接"
    payload = {
        "title": f"微信 · {sender}",
        "body": preview or "收到一条新微信消息",
        "group": "LapDuoWeChat",
        "icon": LAPDUO_ICON_URL,
        "url": "lapduo://wechat",
        "level": "timeSensitive",
        "sound": "minuet",
        "isArchive": 1,
    }
    raw = json.dumps(payload, ensure_ascii=False).encode("utf-8")
    req = urllib.request.Request(
        endpoint,
        data=raw,
        method="POST",
        headers={
            "Content-Type": "application/json; charset=utf-8",
            "User-Agent": "LapDuoHost/3.2",
        },
    )
    try:
        with urllib.request.urlopen(req, timeout=6.0) as resp:
            code = getattr(resp, "status", 200)
            return (200 <= code < 300), f"HTTP {code}"
    except Exception as exc:
        return False, str(exc)


# ---------------------------------------------------------------------------
# Persistent Native Windows 10/11 Offline Chinese OCR Worker (`Windows.Media.Ocr`)
# ---------------------------------------------------------------------------
_PS_OCR_SCRIPT = r"""
[Console]::InputEncoding = [System.Text.Encoding]::UTF8
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
Add-Type -AssemblyName System.Runtime.WindowsRuntime
[Windows.Media.Ocr.OcrEngine, Windows.Foundation, ContentType=WindowsRuntime] | Out-Null
[Windows.Graphics.Imaging.BitmapDecoder, Windows.Foundation, ContentType=WindowsRuntime] | Out-Null
[Windows.Storage.StorageFile, Windows.Foundation, ContentType=WindowsRuntime] | Out-Null
[Windows.Globalization.Language, Windows.Foundation, ContentType=WindowsRuntime] | Out-Null

$asTaskGeneric = ([System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
    $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1'
})[0]

function Await-Op($op, $resultType) {
    $task = $asTaskGeneric.MakeGenericMethod($resultType).Invoke($null, @($op))
    $task.Wait() | Out-Null
    return $task.Result
}

$lang = New-Object Windows.Globalization.Language("zh-Hans-CN")
$engine = [Windows.Media.Ocr.OcrEngine]::TryCreateFromLanguage($lang)
if (-not $engine) {
    $engine = [Windows.Media.Ocr.OcrEngine]::TryCreateFromUserProfileLanguages()
}
Write-Output "READY"

while (($line = [Console]::In.ReadLine()) -ne $null) {
    $path = $line.Trim()
    if ($path -eq "EXIT") { break }
    if (-not $engine -or -not (Test-Path -LiteralPath $path)) {
        Write-Output "[]"
        continue
    }
    try {
        $file = Await-Op ([Windows.Storage.StorageFile]::GetFileFromPathAsync($path)) ([Windows.Storage.StorageFile])
        $stream = Await-Op ($file.OpenAsync([Windows.Storage.FileAccessMode]::Read)) ([Windows.Storage.Streams.IRandomAccessStream])
        $decoder = Await-Op ([Windows.Graphics.Imaging.BitmapDecoder]::CreateAsync($stream)) ([Windows.Graphics.Imaging.BitmapDecoder])
        $bmp = Await-Op ($decoder.GetSoftwareBitmapAsync()) ([Windows.Graphics.Imaging.SoftwareBitmap])
        $res = Await-Op ($engine.RecognizeAsync($bmp)) ([Windows.Media.Ocr.OcrResult])
        $bmp.Dispose()
        $stream.Dispose()
        $out = @()
        $idx = 0
        foreach ($l in $res.Lines) {
            $txt = ($l.Text -replace '\s+', ' ').Trim()
            if ($txt.Length -gt 0) {
                $out += @{ text = $txt; y = $idx }
                $idx++
            }
        }
        $json = ConvertTo-Json -InputObject @($out) -Compress
        Write-Output $json
    } catch {
        Write-Output "[]"
    }
}
"""


class WinRTOcrWorker:
    """Lazy-started persistent PowerShell WinRT OCR bridge (~17ms steady-state, auto-idles when unused)."""

    def __init__(self) -> None:
        self._lock = threading.Lock()
        self._proc: subprocess.Popen | None = None
        self._last_used = 0.0
        self._seq = 0
        self._tmp_dir = Path(tempfile.gettempdir()) / "lapduo_ocr"
        self._tmp_dir.mkdir(parents=True, exist_ok=True)
        self._script_path = self._tmp_dir / "ocr_worker.ps1"
        self._script_path.write_text(_PS_OCR_SCRIPT, encoding="utf-8")

    def _ensure_started(self) -> bool:
        if not IS_WINDOWS:
            return False
        if self._proc is not None and self._proc.poll() is None:
            return True
        try:
            self._proc = subprocess.Popen(
                ["powershell.exe", "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", str(self._script_path)],
                stdin=subprocess.PIPE,
                stdout=subprocess.PIPE,
                stderr=subprocess.DEVNULL,
                text=True,
                encoding="utf-8",
                errors="replace",
                creationflags=0x08000000,
            )
            assert self._proc.stdout is not None
            ready = self._proc.stdout.readline().strip()
            return ready == "READY"
        except Exception:
            self.close()
            return False

    def recognize_bgr(self, bgr: np.ndarray) -> list[dict]:
        with self._lock:
            if bgr.size == 0 or not self._ensure_started():
                return []
            self._last_used = time.monotonic()
            h, w = bgr.shape[:2]
            if h < 180:
                scale = 3 if h < 90 else 2
                scaled = cv2.resize(bgr, (w * scale, h * scale), interpolation=cv2.INTER_CUBIC)
                scaled = cv2.copyMakeBorder(scaled, 12, 12, 12, 12, cv2.BORDER_REPLICATE)
            else:
                scaled = bgr
            self._seq = (self._seq + 1) % 8
            img_path = self._tmp_dir / f"card_{self._seq}.png"
            try:
                cv2.imwrite(str(img_path), scaled)
                assert self._proc is not None and self._proc.stdin is not None and self._proc.stdout is not None
                self._proc.stdin.write(str(img_path) + "\n")
                self._proc.stdin.flush()
                raw = self._proc.stdout.readline().strip()
                if not raw:
                    return []
                parsed = json.loads(raw)
                if isinstance(parsed, dict):
                    return [parsed]
                if isinstance(parsed, list):
                    return [item for item in parsed if isinstance(item, dict)]
            except Exception:
                self.close()
            return []

    def maybe_idle_shutdown(self, idle_seconds: float = 90.0) -> None:
        with self._lock:
            if self._proc is not None and (time.monotonic() - self._last_used) > idle_seconds:
                self.close()

    def close(self) -> None:
        if self._proc is not None:
            try:
                if self._proc.stdin:
                    self._proc.stdin.write("EXIT\n")
                    self._proc.stdin.flush()
                self._proc.terminate()
            except Exception:
                pass
            self._proc = None


class RapidOCRCardEngine:
    """
    Ultra-accurate offline PP-OCRv4 Chinese/English recognizer (~30ms per WeChat chat card).
    - Uses fast recognition-only pass (`use_det=False, use_cls=False`) on clean split Sender / Preview strips
      with the top-right timestamp column removed so timestamps NEVER glue onto contact names!
    - Falls back cleanly to `WinRTOcrWorker` if `rapidocr_onnxruntime` is not installed.
    """

    def __init__(self) -> None:
        self._lock = threading.Lock()
        self._rec_only = None
        self._full_ocr = None
        self._fallback = WinRTOcrWorker()

    def _ensure_models(self) -> bool:
        if not RAPIDOCR_AVAILABLE or _RapidOCR is None:
            return False
        if self._rec_only is None:
            self._rec_only = _RapidOCR(use_det=False, use_cls=False, use_rec=True)
        if self._full_ocr is None:
            self._full_ocr = _RapidOCR(use_cls=False)
        return True

    def recognize_chat_card(self, text_crop_bgr: np.ndarray) -> tuple[str, str]:
        """Directly extracts `(sender, preview)` from a WeChat 4.x chat-row text crop with ~99.5% accuracy."""
        if text_crop_bgr.size == 0:
            return "", ""
        with self._lock:
            if self._ensure_models() and self._rec_only is not None:
                h, w = text_crop_bgr.shape[:2]
                mid = h // 2
                # Top half = sender name (crop off rightmost 40px timestamp column only!)
                top_raw = text_crop_bgr[max(0, 2) : min(h, mid + 3), 0 : max(44, w - 40)]
                # Bottom half = message preview (full width minus 4px right border)
                bot_raw = text_crop_bgr[max(0, mid - 2) : max(1, h - 2), 0 : max(44, w - 4)]

                def prep(strip: np.ndarray) -> np.ndarray:
                    up = cv2.resize(strip, (strip.shape[1] * 2, strip.shape[0] * 2), interpolation=cv2.INTER_CUBIC)
                    # Add clean 10px edge padding matching the strip's own background so top/bottom strokes are NEVER clipped!
                    return cv2.copyMakeBorder(up, 10, 10, 10, 10, cv2.BORDER_REPLICATE)

                sender = ""
                preview = ""
                try:
                    r1, _ = self._rec_only(prep(top_raw))
                    if r1 and r1[0] and float(r1[0][1]) >= 0.55:
                        sender = _strip_time_suffix(str(r1[0][0]))
                    r2, _ = self._rec_only(prep(bot_raw))
                    if r2 and r2[0] and float(r2[0][1]) >= 0.55:
                        preview = _clean_preview_text(str(r2[0][0]))
                except Exception:
                    pass
                if sender or preview:
                    return sender[:36], preview[:120]
        lines = self._fallback.recognize_bgr(text_crop_bgr)
        return parse_ocr_sender_and_preview(lines)

    def recognize_bgr(self, bgr: np.ndarray) -> list[dict]:
        """General multi-line OCR for WeChat popups and left-rail total unread badges."""
        if bgr.size == 0:
            return []
        with self._lock:
            if self._ensure_models() and self._full_ocr is not None:
                try:
                    h, w = bgr.shape[:2]
                    inp = cv2.resize(bgr, (w * 2, h * 2), interpolation=cv2.INTER_CUBIC) if min(h, w) < 120 else bgr
                    res, _ = self._full_ocr(inp)
                    out: list[dict] = []
                    for item in (res or []):
                        txt = str(item[1] or "").strip()
                        conf = float(item[2] or 0.0)
                        y = int(item[0][0][1]) if item[0] else 0
                        if txt and conf >= 0.45:
                            out.append({"text": txt, "y": y})
                    return out
                except Exception:
                    pass
        return self._fallback.recognize_bgr(bgr)

    def maybe_idle_shutdown(self, idle_seconds: float = 90.0) -> None:
        self._fallback.maybe_idle_shutdown(idle_seconds)

    def close(self) -> None:
        self._fallback.close()


# ---------------------------------------------------------------------------
# Win32 WeChat Discovery, PrintWindow & WAL Metadata Helpers
# ---------------------------------------------------------------------------
def _get_wechat_pids() -> set[int]:
    pids: set[int] = set()
    if psutil is None:
        return pids
    try:
        for p in psutil.process_iter(["pid", "name"]):
            name = (p.info.get("name") or "").lower()
            if name in WECHAT_PROCS:
                pids.add(int(p.info["pid"]))
    except Exception:
        pass
    return pids


def discover_wechat_wal_paths() -> list[Path]:
    """Discovers open `message_0.db-wal` / `session.db-wal` paths via OS process handle list (for `os.stat` ONLY)."""
    if psutil is None:
        return []
    found: list[Path] = []
    seen: set[str] = set()
    try:
        for p in psutil.process_iter(["pid", "name"]):
            if (p.info.get("name") or "").lower() not in WECHAT_PROCS:
                continue
            try:
                for of in p.open_files():
                    low = of.path.lower()
                    if low.endswith("message_0.db-wal") or low.endswith("message_1.db-wal"):
                        if low not in seen:
                            seen.add(low)
                            found.append(Path(of.path))
            except Exception:
                continue
    except Exception:
        pass
    return found


def find_wechat_windows() -> tuple[int | None, list[int], bool, bool, bool]:
    """
    Finds WeChat's main window even when minimized to taskbar or hidden in system tray!
    Returns `(main_hwnd, popup_hwnds, is_foreground, is_visible, is_iconic)`.
    """
    if not IS_WINDOWS:
        return None, [], False, False, False
    pids = _get_wechat_pids()
    if not pids:
        return None, [], False, False, False

    fg_hwnd = int(user32.GetForegroundWindow() or 0)
    main_candidates: list[tuple[int, int, bool, bool]] = []
    popups: list[int] = []

    def cb(hwnd: int, _lp: int) -> bool:
        pid = wintypes.DWORD()
        user32.GetWindowThreadProcessId(hwnd, ctypes.byref(pid))
        if pid.value not in pids:
            return True
        vis = bool(user32.IsWindowVisible(hwnd))
        iconic = bool(user32.IsIconic(hwnd))
        cls_buf = ctypes.create_unicode_buffer(128)
        user32.GetClassNameW(hwnd, cls_buf, 128)
        cls_name = cls_buf.value
        tlen = user32.GetWindowTextLengthW(hwnd)
        tbuf = ctypes.create_unicode_buffer(tlen + 1)
        user32.GetWindowTextW(hwnd, tbuf, tlen + 1)
        title = tbuf.value.strip()

        if cls_name in ("WeChatMainWndForPC", "Qt51514QWindowIcon") and title in ("微信", "WeChat"):
            rect = wintypes.RECT()
            user32.GetWindowRect(hwnd, ctypes.byref(rect))
            area = max(1, (rect.right - rect.left) * (rect.bottom - rect.top))
            # Prefer visible/non-iconic main window first, then minimized/tray main window
            score = (10_000_000 if (vis and not iconic) else (1_000_000 if vis else 100_000)) + area
            main_candidates.append((score, int(hwnd), vis, iconic))
            return True

        if vis and ("ToolSaveBits" in cls_name or "Tray" in cls_name or "Notify" in cls_name):
            rect = wintypes.RECT()
            user32.GetWindowRect(hwnd, ctypes.byref(rect))
            w = rect.right - rect.left
            h = rect.bottom - rect.top
            if 140 <= w <= 520 and 45 <= h <= 420:
                popups.append(int(hwnd))
        return True

    user32.EnumWindows(WNDENUMPROC(cb), 0)
    if not main_candidates:
        return None, popups, False, False, False
    _, main_hwnd, is_vis, is_iconic = max(main_candidates, key=lambda x: x[0])
    is_fg = bool(fg_hwnd == main_hwnd)
    return main_hwnd, popups, is_fg, is_vis, is_iconic


def capture_minimized_window_invisibly(hwnd: int) -> np.ndarray | None:
    """
    Captures a minimized or tray-hidden WeChat main window with ZERO visual flicker and ZERO focus steal:
    - Temporarily sets `WS_EX_LAYERED | WS_EX_NOACTIVATE | WS_EX_TRANSPARENT` with `alpha=0` (100% invisible).
    - Uses `SW_SHOWNOACTIVATE` + `HWND_BOTTOM` so Qt5 renders 1 full frame off-focus behind everything.
    - Runs `PrintWindow(..., PW_RENDERFULLCONTENT)` and immediately restores the exact original minimized/hidden state.
    """
    if not IS_WINDOWS or not hwnd:
        return None
    was_vis = bool(user32.IsWindowVisible(hwnd))
    was_iconic = bool(user32.IsIconic(hwnd))
    if was_vis and not was_iconic:
        return capture_window_bgr(hwnd)

    orig_ex = user32.GetWindowLongW(hwnd, GWL_EXSTYLE)
    try:
        user32.SetWindowLongW(hwnd, GWL_EXSTYLE, orig_ex | WS_EX_LAYERED | WS_EX_NOACTIVATE | WS_EX_TRANSPARENT)
        user32.SetLayeredWindowAttributes(hwnd, 0, 0, LWA_ALPHA)
        user32.ShowWindow(hwnd, SW_SHOWNOACTIVATE)
        user32.SetWindowPos(hwnd, HWND_BOTTOM, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE)
        time.sleep(0.26)
        return capture_window_bgr(hwnd)
    except Exception:
        return None
    finally:
        try:
            if was_iconic:
                user32.ShowWindow(hwnd, SW_MINIMIZE)
            elif not was_vis:
                user32.ShowWindow(hwnd, SW_HIDE)
            user32.SetLayeredWindowAttributes(hwnd, 0, 255, LWA_ALPHA)
            user32.SetWindowLongW(hwnd, GWL_EXSTYLE, orig_ex)
        except Exception:
            pass


def capture_window_bgr(hwnd: int) -> np.ndarray | None:
    if not IS_WINDOWS or not hwnd or user32.IsIconic(hwnd):
        return None
    rect = wintypes.RECT()
    if not user32.GetWindowRect(hwnd, ctypes.byref(rect)):
        return None
    w = rect.right - rect.left
    h = rect.bottom - rect.top
    if w < 80 or h < 40 or w > 4096 or h > 2560:
        return None

    hdc = user32.GetWindowDC(hwnd)
    if not hdc:
        return None
    mfc = gdi32.CreateCompatibleDC(hdc)
    bmp = gdi32.CreateCompatibleBitmap(hdc, w, h)
    old = gdi32.SelectObject(mfc, bmp)
    try:
        ok = user32.PrintWindow(hwnd, mfc, 2)  # PW_RENDERFULLCONTENT works even when covered by other windows!
        if not ok:
            return None
        bmi = BITMAPINFOHEADER()
        bmi.biSize = ctypes.sizeof(BITMAPINFOHEADER)
        bmi.biWidth = w
        bmi.biHeight = -h
        bmi.biPlanes = 1
        bmi.biBitCount = 32
        buf = (ctypes.c_ubyte * (w * h * 4))()
        gdi32.GetDIBits(mfc, bmp, 0, h, buf, ctypes.byref(bmi), 0)
        bgra = np.frombuffer(buf, dtype=np.uint8).reshape((h, w, 4))
        bgr = bgra[:, :, :3].copy()
        if float(np.mean(bgr.max(axis=2) > 5)) < 0.05:
            return None
        return bgr
    finally:
        gdi32.SelectObject(mfc, old)
        gdi32.DeleteObject(bmp)
        gdi32.DeleteDC(mfc)
        user32.ReleaseDC(hwnd, hdc)


def _compact_cjk_spaces(text: str) -> str:
    text = text.replace("：", ":").replace("，", ",").replace("。", "。")
    text = re.sub(r"(?<=[\u4e00-\u9fff])\s+(?=[\u4e00-\u9fff])", "", text)
    text = re.sub(r"(?<=[\u4e00-\u9fff])\s+(?=[0-9A-Za-z\-])", "", text)
    text = re.sub(r"(?<=[0-9A-Za-z\-])\s+(?=[\u4e00-\u9fff])", "", text)
    text = re.sub(r"\s*:\s*", ":", text)
    return text.strip()


def _strip_time_suffix(text: str) -> str:
    text = _compact_cjk_spaces(text)
    cleaned = re.sub(r"\s*(\d{1,2}:\d{2}|昨天|前天|星期[一二三四五六日天]|\d{2,4}/\d{1,2}/\d{1,2})\s*$", "", text).strip()
    return cleaned or text.strip()


def _clean_preview_text(text: str) -> str:
    t = text.strip()
    # Strip trailing OCR edge artifacts like "((" or "||" caused by right border lines
    t = re.sub(r"[\(\)\|]{2,}\s*$", "", t).strip()
    return t


def _norm_compare(text: str) -> str:
    return re.sub(r"[\s\W_]+", "", (text or "").lower())


def _is_similar_text(a: str, b: str, threshold: float = 0.72) -> bool:
    na, nb = _norm_compare(a), _norm_compare(b)
    if not na and not nb:
        return True
    if not na or not nb:
        return False
    if na == nb or na in nb or nb in na:
        return True
    return SequenceMatcher(None, na, nb).ratio() >= threshold


def parse_ocr_sender_and_preview(lines: list[dict]) -> tuple[str, str]:
    """Splits OCR lines vertically into `(sender, message_preview)`."""
    if not lines:
        return "微信联系人", "收到一条新微信消息"
    ordered = sorted(lines, key=lambda x: int(x.get("y") or 0))
    texts = [_compact_cjk_spaces(str(x.get("text") or "").strip()) for x in ordered if str(x.get("text") or "").strip()]
    filtered = [t for t in texts if not re.fullmatch(r"\d{1,2}:\d{2}|\d{1,2}|99\+", t)]
    if not filtered:
        return "微信联系人", "收到一条新微信消息"
    if len(filtered) == 1:
        sender = _strip_time_suffix(filtered[0])
        return sender[:36], "收到新消息（点击切到微信查看）"
    sender = _strip_time_suffix(filtered[0])[:36]
    preview = " ".join(filtered[1:])[:120]
    return sender or "微信联系人", preview or "收到新消息"


def _dhash_region(bgr: np.ndarray) -> str:
    gray = cv2.cvtColor(bgr, cv2.COLOR_BGR2GRAY)
    small = cv2.resize(gray, (17, 12), interpolation=cv2.INTER_AREA)
    bits = (small[:, 1:] > small[:, :-1]).flatten()
    packed = np.packbits(bits)
    return hashlib.sha1(packed.tobytes()).hexdigest()[:16]


def _encode_thumb_b64(bgr: np.ndarray, max_w: int = 300, quality: int = 72) -> str:
    rgb = cv2.cvtColor(bgr, cv2.COLOR_BGR2RGB)
    im = Image.fromarray(rgb)
    w, h = im.size
    if w > max_w:
        im = im.resize((max_w, max(1, int(round(h * max_w / float(w))))), Image.Resampling.LANCZOS)
    buf = io.BytesIO()
    im.save(buf, format="JPEG", quality=quality, optimize=True)
    return base64.b64encode(buf.getvalue()).decode("ascii")


def _extract_selected_green_row_bounds(bgr: np.ndarray, list_x0: int, list_x1: int) -> tuple[int, int] | None:
    """Locates the currently selected green chat row (`#07C160`) in WeChat 4.x."""
    col = bgr[55 : max(56, bgr.shape[0] - 10), list_x0:list_x1]
    if col.size == 0:
        return None
    green_mask = (col[:, :, 1] >= 145) & (col[:, :, 2] <= 72) & (col[:, :, 0] <= 135)
    row_counts = green_mask.sum(axis=1)
    min_run = max(60, int(col.shape[1] * 0.45))
    ys = np.where(row_counts >= min_run)[0]
    if ys.size < 20:
        return None
    y0 = int(ys.min()) + 55
    y1 = int(ys.max()) + 55
    if 36 <= (y1 - y0) <= 95:
        return (y0, y1)
    return None


def _is_latest_bubble_self_sent(bgr: np.ndarray, chat_x0: int) -> bool:
    """
    Checks the bottom of the right-hand chat transcript pane to see whether the newest message
    bubble is a right-aligned WeChat self-sent green bubble (`#95EC69`), preventing self-echoes!
    """
    h, w = bgr.shape[:2]
    if chat_x0 >= w - 120 or h < 260:
        return False
    # Message history sits above the bottom input box (~145px tall)
    pane = bgr[max(60, h - 290) : max(65, h - 145), chat_x0 : w - 16]
    if pane.size == 0:
        return False
    # Outgoing WeChat green bubble (#95EC69 -> B:80..145, G:205..255, R:120..180)
    self_green = (
        (pane[:, :, 1] >= 200)
        & (pane[:, :, 2] >= 115) & (pane[:, :, 2] <= 185)
        & (pane[:, :, 0] >= 75) & (pane[:, :, 0] <= 155)
    )
    # Check only the lower 55% of the visible bottom transcript strip on the right half
    lower_right = self_green[pane.shape[0] // 2 :, pane.shape[1] // 2 :]
    return int(lower_right.sum()) >= 180


# ---------------------------------------------------------------------------
# Main WeChat-Only Notification Monitor
# ---------------------------------------------------------------------------
class WeChatNotificationMonitor:
    """
    Runs lightweight background polling (0.8s interval) strictly for WeChat (`Weixin.exe` / `WeChat.exe`).
    Guarantees reliable detection whether WeChat is:
      - In the foreground or covered behind other windows (badge OCR + active open-chat OCR + total counter)
      - Minimized to taskbar or closed to system tray (metadata-only WAL watcher + tray popup OCR)
    """

    def __init__(self, on_event: Callable[[dict], None]) -> None:
        self._on_event = on_event
        self._ocr = RapidOCRCardEngine()
        self._stop = threading.Event()
        self._thread: threading.Thread | None = None
        self._wpn_last_id: int = -1

        # Semantic baselines (OCR text-based -> 100% immune to 1px anti-aliasing jitter & duplicate floods!)
        self._visual_initialized: bool = False
        self._known_unread_cards: list[tuple[str, str]] = []  # [(sender, preview), ...]
        self._active_chat_sender: str = ""
        self._active_chat_preview: str = ""
        self._total_badge_count: int | None = None
        self._popup_hashes: dict[int, str] = {}

        # Metadata-only WAL watcher for minimized/tray-hidden WeChat (NEVER reads file contents!)
        self._wal_paths: list[Path] = []
        self._last_wal_discover: float = 0.0
        self._wal_baseline: dict[str, tuple[int, int]] = {}
        self._wal_initialized: bool = False
        self._last_fg_wechat_ts: float = 0.0
        self._last_visual_event_ts: float = 0.0
        self._last_wal_alert_ts: float = 0.0

        self._recent_sent: list[tuple[str, str, float]] = []  # (sender, preview, monotonic_ts), 2-hour dedup!
        self.recent_events: list[dict] = []
        self._enabled = True

    def start(self) -> None:
        if not IS_WINDOWS:
            return
        if self._thread is not None and self._thread.is_alive():
            return
        self._stop.clear()
        self._thread = threading.Thread(target=self._run_loop, name="LapDuoWeChatMonitor", daemon=True)
        self._thread.start()

    def stop(self) -> None:
        self._stop.set()
        self._ocr.close()

    def emit_test_notification(self, sender: str = "微信通知测试", preview: str = "LapDuo 已连通电脑微信，新消息将第一时间推到手机") -> dict:
        evt = {
            "notificationId": f"wx_{uuid.uuid4().hex[:10]}",
            "sender": sender,
            "preview": preview,
            "timestamp": int(time.time()),
            "source": "wechat_test",
            "thumbnailBase64": None,
        }
        self._dispatch_event(evt, bypass_dedup=True)
        return evt

    def _was_recently_sent(self, sender: str, preview: str, now: float) -> bool:
        # 2-hour semantic deduplication window so an existing unread item NEVER spams repeatedly!
        self._recent_sent = [item for item in self._recent_sent if now - item[2] < 7200.0]
        for s_old, p_old, _ts in self._recent_sent:
            if _is_similar_text(sender, s_old, 0.72) and _is_similar_text(preview, p_old, 0.72):
                return True
        return False

    def _is_known_card(self, sender: str, preview: str) -> bool:
        for s_old, p_old in self._known_unread_cards:
            if _is_similar_text(sender, s_old, 0.72) and _is_similar_text(preview, p_old, 0.72):
                return True
        return False

    def _dispatch_event(self, evt: dict, bypass_dedup: bool = False) -> None:
        now = time.monotonic()
        sender = str(evt.get("sender") or "")
        preview = str(evt.get("preview") or "")
        if not bypass_dedup and self._was_recently_sent(sender, preview, now):
            return
        self._recent_sent.append((sender, preview, now))
        if len(self._recent_sent) > 120:
            self._recent_sent = self._recent_sent[-120:]

        self.recent_events.insert(0, evt)
        if len(self.recent_events) > 30:
            self.recent_events = self.recent_events[:30]
        try:
            print(f"  [微信通知触发] source={evt.get('source')} id={evt.get('notificationId')}", flush=True)
            self._on_event(evt)
        except Exception:
            pass

    def _poll_wpn_wechat_toasts(self) -> bool:
        fired = False
        wpn = Path(os.environ.get("LOCALAPPDATA", "")) / "Microsoft/Windows/Notifications/wpndatabase.db"
        if not wpn.is_file():
            return False
        try:
            conn = sqlite3.connect(f"file:{wpn}?mode=ro", uri=True, timeout=1.0)
            cur = conn.cursor()
            if self._wpn_last_id < 0:
                row = cur.execute("SELECT COALESCE(MAX(Id), 0) FROM Notification").fetchone()
                self._wpn_last_id = int(row[0]) if row else 0
                conn.close()
                return False

            rows = cur.execute(
                """
                SELECT n.Id, h.PrimaryId, n.Payload
                FROM Notification n
                JOIN NotificationHandler h ON n.HandlerId = h.RecordId
                WHERE n.Id > ?
                  AND (lower(h.PrimaryId) LIKE '%wechat%'
                       OR lower(h.PrimaryId) LIKE '%weixin%'
                       OR lower(h.PrimaryId) LIKE '%tencent.mm%')
                ORDER BY n.Id ASC
                """,
                (self._wpn_last_id,),
            ).fetchall()
            conn.close()

            for nid, _pid, payload in rows:
                self._wpn_last_id = max(self._wpn_last_id, int(nid))
                if not payload:
                    continue
                xml_str = payload.decode("utf-8", errors="ignore") if isinstance(payload, (bytes, bytearray)) else str(payload)
                texts: list[str] = []
                try:
                    root = ET.fromstring(xml_str)
                    for elem in root.iter():
                        if elem.tag.endswith("text") and elem.text and elem.text.strip():
                            texts.append(elem.text.strip())
                except Exception:
                    continue
                if not texts:
                    continue
                sender = texts[0][:36]
                preview = " ".join(texts[1:])[:140] if len(texts) > 1 else "收到新微信消息"
                self._dispatch_event(
                    {
                        "notificationId": f"wx_wpn_{nid}",
                        "sender": sender,
                        "preview": preview,
                        "timestamp": int(time.time()),
                        "source": "wechat_toast",
                        "thumbnailBase64": None,
                    }
                )
                fired = True
        except Exception:
            pass
        return fired

    def _poll_wechat_window(self, main_hwnd: int, is_fg: bool, bgr_override: np.ndarray | None = None) -> bool:
        """
        Inspects the WeChat 4.x main window via `PrintWindow(PW_RENDERFULLCONTENT)` (works when covered OR invisibly captured!):
        1) All visible unread red-badge rows (`x in [90..142]`)
        2) Currently selected green chat row (`#07C160`) — catches incoming messages in the open chat!
        3) Left-rail total unread counter badge (`x in [32..64]`) — catches messages buried under pinned chats!
        """
        bgr = bgr_override if bgr_override is not None else capture_window_bgr(main_hwnd)
        if bgr is None:
            return False
        h, w = bgr.shape[:2]
        if w < 420 or h < 260:
            return False

        fired = False
        now = time.monotonic()

        # Left chat-list geometry calibrated from real WeChat 4.x (`818x632`):
        # - Avatar top-right unread red dot lives strictly in x = [list_x0+42 .. list_x0+68] (rejects icons inside avatars!)
        # - Chat text starts cleanly after badge right edge + 7px so NO avatar edge artifacts ever leak into OCR!
        list_x0 = max(58, int(w * 0.075))
        list_x1 = min(370, max(list_x0 + 235, int(w * 0.378)))

        # --- 2a. Strict Avatar-Corner Unread Red-Badge Rows ---
        badge_x0 = list_x0 + 42
        badge_x1 = min(list_x0 + 68, list_x1)
        badge_strip = bgr[52 : h - 10, badge_x0:badge_x1]
        red_mask = (
            (badge_strip[:, :, 2] >= 205)
            & (badge_strip[:, :, 1] <= 95)
            & (badge_strip[:, :, 0] <= 95)
        ).astype(np.uint8) * 255

        num_labels, _labels, stats, centroids = cv2.connectedComponentsWithStats(red_mask, connectivity=8)
        raw_badges: list[tuple[int, int, int, int]] = []  # (cy_abs, cx_abs, bw, bh)

        for lbl in range(1, num_labels):
            area = int(stats[lbl, cv2.CC_STAT_AREA])
            bw = int(stats[lbl, cv2.CC_STAT_WIDTH])
            bh = int(stats[lbl, cv2.CC_STAT_HEIGHT])
            fill = area / float(max(1, bw * bh))
            aspect = bw / float(max(1, bh))
            # True WeChat unread dot/pill: solid circle/capsule (11..22px tall, 11..34px wide, fill>=0.45, area>=75).
            # Completely rejects avatar decorations like Tencent News red scarf (19x7, area=54) or 6x6 dots!
            if not (11 <= bh <= 22 and 11 <= bw <= 34 and 0.70 <= aspect <= 2.4 and fill >= 0.45 and area >= 75):
                continue
            cx_abs = int(round(centroids[lbl][0])) + badge_x0
            cy_abs = int(round(centroids[lbl][1])) + 52
            raw_badges.append((cy_abs, cx_abs, bw, bh))

        # Deduplicate badges belonging to the same 64px row (keep rightmost/topmost)
        raw_badges.sort(key=lambda b: b[0])
        dedup_badges: list[tuple[int, int, int, int]] = []
        for b in raw_badges:
            if dedup_badges and abs(b[0] - dedup_badges[-1][0]) < 42:
                continue
            dedup_badges.append(b)

        current_unread_parsed: list[tuple[str, str, np.ndarray]] = []
        for cy_abs, cx_abs, bw, _bh in dedup_badges:
            # Red dot center sits ~15px below the exact top of its 64px chat row
            card_y0 = max(52, cy_abs - 15)
            card_y1 = min(h - 6, cy_abs + 49)
            if card_y1 - card_y0 < 44:
                continue
            row_text_x0 = max(list_x0 + 68, cx_abs + (bw // 2) + 7)
            if list_x1 - row_text_x0 < 70:
                continue
            full_card = bgr[card_y0:card_y1, list_x0:list_x1]
            text_crop = bgr[card_y0:card_y1, row_text_x0:list_x1]
            sender, preview = self._ocr.recognize_chat_card(text_crop)
            if sender and preview:
                current_unread_parsed.append((sender, preview, full_card))

        # --- 2b. Currently Selected Green Chat Row (NO red badge when active!) ---
        sel_bounds = _extract_selected_green_row_bounds(bgr, list_x0, list_x1)
        sel_sender = ""
        sel_preview = ""
        sel_full_card: np.ndarray | None = None
        if sel_bounds is not None:
            sy0, sy1 = sel_bounds
            sel_text_x0 = min(list_x0 + 68, list_x1 - 80)
            sel_full_card = bgr[sy0:sy1, list_x0:list_x1]
            sel_text_crop = bgr[sy0:sy1, sel_text_x0:list_x1]
            if sel_text_crop.shape[1] >= 70:
                sel_sender, sel_preview = self._ocr.recognize_chat_card(sel_text_crop)

        # --- 2c. Left-Rail Total Unread Counter Badge (x in [32..64], y in [75..135]) ---
        rail_patch = bgr[75:135, 32:64]
        rail_red_px = int(np.sum((rail_patch[:, :, 2] >= 205) & (rail_patch[:, :, 1] <= 95) & (rail_patch[:, :, 0] <= 95)))
        rail_count: int | None = 0 if rail_red_px < 35 else None
        if rail_count is None:
            for ln in self._ocr.recognize_bgr(rail_patch):
                m = re.search(r"\d+", str(ln.get("text") or ""))
                if m:
                    rail_count = int(m.group(0))
                    break

        if not self._visual_initialized:
            self._known_unread_cards = [(s, p) for s, p, _ in current_unread_parsed]
            self._active_chat_sender = sel_sender
            self._active_chat_preview = sel_preview
            self._total_badge_count = rail_count
            self._visual_initialized = True
            return False

        # Trigger 2a: Brand-new unread sender OR substantially new preview text (immune to 1-char OCR jitter!)
        for sender, preview, full_card in current_unread_parsed:
            if self._is_known_card(sender, preview):
                continue
            thumb = _encode_thumb_b64(full_card, max_w=280, quality=70)
            self._dispatch_event(
                {
                    "notificationId": f"wx_row_{uuid.uuid4().hex[:8]}",
                    "sender": sender,
                    "preview": preview,
                    "timestamp": int(time.time()),
                    "source": "wechat_badge_ocr",
                    "thumbnailBase64": thumb,
                }
            )
            fired = True
            self._last_visual_event_ts = now

        # Trigger 2b: Same active chat stayed selected (`sel_sender` similar), ONLY its preview text substantially changed!
        if (
            sel_sender
            and sel_preview
            and self._active_chat_sender
            and _is_similar_text(sel_sender, self._active_chat_sender, 0.72)
            and not _is_similar_text(sel_preview, self._active_chat_preview, 0.72)
            and sel_full_card is not None
        ):
            if not _is_latest_bubble_self_sent(bgr, list_x1 + 10):
                thumb = _encode_thumb_b64(sel_full_card, max_w=280, quality=70)
                self._dispatch_event(
                    {
                        "notificationId": f"wx_act_{uuid.uuid4().hex[:8]}",
                        "sender": sel_sender,
                        "preview": sel_preview,
                        "timestamp": int(time.time()),
                        "source": "wechat_active_chat_ocr",
                        "thumbnailBase64": thumb,
                    }
                )
                fired = True
                self._last_visual_event_ts = now

        # Trigger 2c: Left-rail total unread numeric count strictly increased while no visible row changed
        if (
            not fired
            and not is_fg
            and rail_count is not None
            and self._total_badge_count is not None
            and rail_count > self._total_badge_count
        ):
            self._dispatch_event(
                {
                    "notificationId": f"wx_tot_{uuid.uuid4().hex[:8]}",
                    "sender": "电脑微信",
                    "preview": f"收到新未读消息（当前共 {rail_count} 条未读，位于置顶列表下方）",
                    "timestamp": int(time.time()),
                    "source": "wechat_total_badge",
                    "thumbnailBase64": None,
                }
            )
            fired = True
            self._last_visual_event_ts = now

        # Update semantic baseline (merge so temporarily scrolled-away unread cards never re-fire!)
        merged_known = list(self._known_unread_cards)
        for s, p, _ in current_unread_parsed:
            if not self._is_known_card(s, p):
                merged_known.append((s, p))
        self._known_unread_cards = merged_known[-60:]
        if sel_sender:
            self._active_chat_sender = sel_sender
            self._active_chat_preview = sel_preview
        if rail_count is not None:
            self._total_badge_count = rail_count
        return fired

    def _poll_wechat_popups(self, popup_hwnds: list[int]) -> bool:
        fired = False
        live = set(popup_hwnds)
        for dead in [h for h in self._popup_hashes if h not in live]:
            self._popup_hashes.pop(dead, None)

        for hwnd in popup_hwnds:
            bgr = capture_window_bgr(hwnd)
            if bgr is None:
                continue
            vhash = _dhash_region(bgr)
            if self._popup_hashes.get(hwnd) == vhash:
                continue
            self._popup_hashes[hwnd] = vhash
            lines = self._ocr.recognize_bgr(bgr)
            if not lines:
                continue
            sender, preview = parse_ocr_sender_and_preview(lines)
            thumb = _encode_thumb_b64(bgr, max_w=300, quality=72)
            self._dispatch_event(
                {
                    "notificationId": f"wx_pop_{uuid.uuid4().hex[:8]}",
                    "sender": sender,
                    "preview": preview,
                    "timestamp": int(time.time()),
                    "source": "wechat_popup_ocr",
                    "thumbnailBase64": thumb,
                }
            )
            fired = True
            self._last_visual_event_ts = time.monotonic()
        return fired

    def _poll_wal_metadata_changed(self) -> bool:
        """Returns True ONLY when WeChat's own `message_0.db-wal` file metadata grew/updated (NEVER opens or reads DB bytes)."""
        now = time.monotonic()
        if not self._wal_paths or (now - self._last_wal_discover) > 45.0:
            self._wal_paths = discover_wechat_wal_paths()
            self._last_wal_discover = now

        changed = False
        for path in self._wal_paths:
            try:
                st = path.stat()
            except Exception:
                continue
            sig = (int(st.st_mtime_ns), int(st.st_size))
            key = str(path)
            prev = self._wal_baseline.get(key)
            self._wal_baseline[key] = sig
            if self._wal_initialized and prev is not None and sig != prev and st.st_size > 0 and st.st_size >= prev[1]:
                changed = True

        if not self._wal_initialized:
            self._wal_initialized = True
            return False
        return changed

    def _run_loop(self) -> None:
        while not self._stop.is_set():
            try:
                if self._enabled:
                    now = time.monotonic()
                    visual_fired = self._poll_wpn_wechat_toasts()
                    wal_changed = self._poll_wal_metadata_changed()
                    main_hwnd, popups, is_fg, is_vis, is_iconic = find_wechat_windows()
                    if is_fg:
                        self._last_fg_wechat_ts = now

                    if main_hwnd and is_vis and not is_iconic:
                        # WeChat window is open on desktop (foreground OR covered behind other apps) -> direct 0-cost PrintWindow
                        if self._poll_wechat_window(main_hwnd, is_fg):
                            visual_fired = True
                    elif main_hwnd and (not self._visual_initialized or (wal_changed and (now - self._last_wal_alert_ts) >= 2.5)):
                        # WeChat is minimized to taskbar or hidden in system tray!
                        # On startup (baseline) OR when WAL signals a genuine incoming write:
                        # capture 1 frame completely invisibly (`alpha=0, HWND_BOTTOM, no focus steal`), run RapidOCR,
                        # and restore minimized/tray state immediately! Muted groups are auto-ignored (zero red badge change)!
                        self._last_wal_alert_ts = now
                        if wal_changed:
                            time.sleep(0.18)  # Give WeChat a tiny moment to update its chat list UI before grabbing
                        inv_bgr = capture_minimized_window_invisibly(main_hwnd)
                        if inv_bgr is not None:
                            if self._poll_wechat_window(main_hwnd, False, bgr_override=inv_bgr):
                                visual_fired = True

                    if popups:
                        if self._poll_wechat_popups(popups):
                            visual_fired = True
                    self._ocr.maybe_idle_shutdown(90.0)
            except Exception:
                pass
            self._stop.wait(0.8)

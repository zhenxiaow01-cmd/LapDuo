#!/usr/bin/env python3
"""
WeChat-Only Real-Time Message Notification Monitor (`host/wechat_notifier.py` v3.1.0)
=====================================================================================
Strictly monitors ONLY WeChat (`Weixin.exe` / `WeChat.exe`) — NEVER captures or forwards
notifications from Chrome, Antigravity, system updates, or any other Windows apps.

100% Read-Only & Account-Safe (Zero process injection, zero memory hooks):
  Source 1: Windows Notification Center DB (`wpndatabase.db`, strictly filtered to WeChat/Weixin handlers)
  Source 2: Non-intrusive `PrintWindow(PW_RENDERFULLCONTENT)` on the WeChat main window's left chat list,
            detecting red unread badges (`#FA5151`) and content changes -> Windows native offline `zh-Hans-CN`
            WinRT OCR extracts `(sender, preview)` + crisp compact preview thumbnail!
  Source 3: Visible WeChat tray notification popup windows (`Qt*QWindowToolSaveBits`) when WeChat is minimized.
"""

from __future__ import annotations

import asyncio
import base64
import ctypes
from ctypes import wintypes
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

LAPDUO_ICON_URL = (
    "https://raw.githubusercontent.com/zhenxiaow01-cmd/LapDuo/main/"
    "App/Assets.xcassets/AppIcon.appiconset/AppIcon-Default.png"
)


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

import cv2
import numpy as np
from PIL import Image

try:
    import psutil
except Exception:
    psutil = None

IS_WINDOWS = os.name == "nt"
WECHAT_PROCS = {"weixin.exe", "wechat.exe"}

if IS_WINDOWS:
    user32 = ctypes.windll.user32
    gdi32 = ctypes.windll.gdi32
    WNDENUMPROC = ctypes.WINFUNCTYPE(wintypes.BOOL, wintypes.HWND, wintypes.LPARAM)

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
    """Lazy-started persistent PowerShell WinRT OCR bridge (~35ms per card, auto-idles when unused)."""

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
            # Upscale small UI text 3x + subtle white border for ultra-sharp Chinese OCR accuracy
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


# ---------------------------------------------------------------------------
# Win32 WeChat Window Discovery & PrintWindow Helpers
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


def find_wechat_windows() -> tuple[int | None, list[int]]:
    """Returns `(main_hwnd, popup_hwnds)` belonging strictly to `Weixin.exe` / `WeChat.exe`."""
    if not IS_WINDOWS:
        return None, []
    pids = _get_wechat_pids()
    if not pids:
        return None, []

    main_candidates: list[tuple[int, int]] = []
    popups: list[int] = []

    def cb(hwnd: int, _lp: int) -> bool:
        if not user32.IsWindowVisible(hwnd):
            return True
        pid = wintypes.DWORD()
        user32.GetWindowThreadProcessId(hwnd, ctypes.byref(pid))
        if pid.value not in pids:
            return True
        cls_buf = ctypes.create_unicode_buffer(128)
        user32.GetClassNameW(hwnd, cls_buf, 128)
        cls_name = cls_buf.value
        tlen = user32.GetWindowTextLengthW(hwnd)
        tbuf = ctypes.create_unicode_buffer(tlen + 1)
        user32.GetWindowTextW(hwnd, tbuf, tlen + 1)
        title = tbuf.value.strip()

        rect = wintypes.RECT()
        user32.GetWindowRect(hwnd, ctypes.byref(rect))
        w = rect.right - rect.left
        h = rect.bottom - rect.top
        if w < 100 or h < 40:
            return True

        if cls_name in ("WeChatMainWndForPC", "Qt51514QWindowIcon") and title in ("微信", "WeChat", "Weixin"):
            main_candidates.append((w * h, int(hwnd)))
        elif "ToolSaveBits" in cls_name or "Tray" in cls_name or "Notify" in cls_name:
            if 140 <= w <= 520 and 45 <= h <= 420:
                popups.append(int(hwnd))
        return True

    user32.EnumWindows(WNDENUMPROC(cb), 0)
    main_hwnd = max(main_candidates, key=lambda x: x[0])[1] if main_candidates else None
    return main_hwnd, popups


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
        ok = user32.PrintWindow(hwnd, mfc, 2)  # PW_RENDERFULLCONTENT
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
    # WinRT zh-Hans OCR inserts spaces between adjacent Chinese characters; strip spaces between CJK chars while preserving English spacing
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


def parse_ocr_sender_and_preview(lines: list[dict]) -> tuple[str, str]:
    """Splits OCR lines vertically into `(sender, message_preview)`."""
    if not lines:
        return "微信联系人", "收到一条新微信消息"
    ordered = sorted(lines, key=lambda x: int(x.get("y") or 0))
    texts = [_compact_cjk_spaces(str(x.get("text") or "").strip()) for x in ordered if str(x.get("text") or "").strip()]
    # Filter pure clock timestamps or single badge digits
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


# ---------------------------------------------------------------------------
# Main WeChat-Only Notification Monitor
# ---------------------------------------------------------------------------
class WeChatNotificationMonitor:
    """
    Runs lightweight background polling (1.5s interval) strictly for WeChat (`Weixin.exe` / `WeChat.exe`).
    Fires `on_event(event_dict)` ONLY when a genuine NEW WeChat message arrives!
    """

    def __init__(self, on_event: Callable[[dict], None]) -> None:
        self._on_event = on_event
        self._ocr = WinRTOcrWorker()
        self._stop = threading.Event()
        self._thread: threading.Thread | None = None
        self._wpn_last_id: int = -1
        self._badge_baseline: dict[int, str] = {}  # row_bucket -> visual hash
        self._badge_initialized: bool = False
        self._popup_hashes: dict[int, str] = {}
        self._recent_sent: dict[str, float] = {}  # dedup_key -> monotonic ts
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

    def _dispatch_event(self, evt: dict, bypass_dedup: bool = False) -> None:
        now = time.monotonic()
        dedup_key = f"{evt.get('sender', '')}|{evt.get('preview', '')}"
        if not bypass_dedup:
            last_ts = self._recent_sent.get(dedup_key, 0.0)
            if now - last_ts < 12.0:
                return
        self._recent_sent[dedup_key] = now
        # Prune old dedup entries
        if len(self._recent_sent) > 80:
            cutoff = now - 60.0
            self._recent_sent = {k: v for k, v in self._recent_sent.items() if v >= cutoff}

        self.recent_events.insert(0, evt)
        if len(self.recent_events) > 30:
            self.recent_events = self.recent_events[:30]
        try:
            self._on_event(evt)
        except Exception:
            pass

    def _poll_wpn_wechat_toasts(self) -> None:
        wpn = Path(os.environ.get("LOCALAPPDATA", "")) / "Microsoft/Windows/Notifications/wpndatabase.db"
        if not wpn.is_file():
            return
        try:
            conn = sqlite3.connect(f"file:{wpn}?mode=ro", uri=True, timeout=1.0)
            cur = conn.cursor()
            if self._wpn_last_id < 0:
                row = cur.execute("SELECT COALESCE(MAX(Id), 0) FROM Notification").fetchone()
                self._wpn_last_id = int(row[0]) if row else 0
                conn.close()
                return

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
        except Exception:
            pass

    def _poll_wechat_window_badges(self, main_hwnd: int) -> None:
        bgr = capture_window_bgr(main_hwnd)
        if bgr is None:
            return
        h, w = bgr.shape[:2]
        if w < 380 or h < 240:
            return

        # WeChat chat list sidebar sits roughly at x=[54..min(340, w*0.42)], y=[52..h-16]
        list_x0 = min(54, int(w * 0.08))
        list_x1 = min(350, max(list_x0 + 180, int(w * 0.36)))
        list_y0 = 52
        list_y1 = max(list_y0 + 80, h - 14)

        sidebar = bgr[list_y0:list_y1, list_x0:list_x1]
        # Detect red unread badge dots (#FA5151 -> high R, low G, low B) strictly on the avatar corner strip
        # Avatar + badge live inside the left ~76px of the chat list column
        badge_strip = sidebar[:, :min(82, sidebar.shape[1])]
        red_mask = (
            (badge_strip[:, :, 2] >= 210)
            & (badge_strip[:, :, 1] <= 98)
            & (badge_strip[:, :, 0] <= 98)
        ).astype(np.uint8) * 255

        num_labels, _labels, stats, centroids = cv2.connectedComponentsWithStats(red_mask, connectivity=8)
        current_rows: dict[int, tuple[str, np.ndarray, np.ndarray]] = {}

        for lbl in range(1, num_labels):
            area = int(stats[lbl, cv2.CC_STAT_AREA])
            bw = int(stats[lbl, cv2.CC_STAT_WIDTH])
            bh = int(stats[lbl, cv2.CC_STAT_HEIGHT])
            if area < 18 or area > 750 or bw > 42 or bh > 32:
                continue
            cy = int(round(centroids[lbl][1]))
            # Bucket row vertically every 44px to identify distinct chat list slots
            row_bucket = cy // 44
            card_y0 = max(0, cy - 12)
            card_y1 = min(sidebar.shape[0], card_y0 + 62)
            if card_y1 - card_y0 < 28:
                continue

            full_card = sidebar[card_y0:card_y1, :]
            # Text portion sits to the right of the avatar (approx x >= 62px inside chat list)
            text_x0 = min(64, max(0, full_card.shape[1] - 120))
            text_crop = full_card[:, text_x0:]
            if text_crop.shape[1] < 40:
                continue
            vhash = _dhash_region(text_crop)
            current_rows[row_bucket] = (vhash, text_crop, full_card)

        if not self._badge_initialized:
            self._badge_baseline = {b: info[0] for b, info in current_rows.items()}
            self._badge_initialized = True
            return

        # Trigger ONLY when a new unread badge row appears or an existing unread card's preview text changed!
        for bucket, (vhash, text_crop, full_card) in current_rows.items():
            prev_hash = self._badge_baseline.get(bucket)
            if prev_hash == vhash:
                continue
            lines = self._ocr.recognize_bgr(text_crop)
            sender, preview = parse_ocr_sender_and_preview(lines)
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

        self._badge_baseline = {b: info[0] for b, info in current_rows.items()}

    def _poll_wechat_popups(self, popup_hwnds: list[int]) -> None:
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

    def _run_loop(self) -> None:
        while not self._stop.is_set():
            try:
                if self._enabled:
                    self._poll_wpn_wechat_toasts()
                    main_hwnd, popups = find_wechat_windows()
                    if main_hwnd:
                        self._poll_wechat_window_badges(main_hwnd)
                    if popups:
                        self._poll_wechat_popups(popups)
                    self._ocr.maybe_idle_shutdown(90.0)
            except Exception:
                pass
            self._stop.wait(1.5)

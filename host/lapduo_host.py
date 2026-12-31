#!/usr/bin/env python3
"""
LapDuo Windows Companion Host (`lapduo_host.py` v1.1)
=====================================================
Sunlogin-style 9-digit fixed Device ID (`本机识别码`) + permanent password / paired device token
+ anytime-anywhere cross-network connectivity (LAN WebSocket + optional Cloudflare WSS Tunnel + WSS MQTT Relay).
"""

from __future__ import annotations

import argparse
import asyncio
import base64
import ctypes
from ctypes import wintypes
import hashlib
import io
import json
import os
import socket
import struct
import subprocess
import sys
import time
from typing import Awaitable, Callable
from urllib.parse import parse_qs, quote

_HOST_DIR = os.path.dirname(os.path.abspath(__file__))
if _HOST_DIR not in sys.path:
    sys.path.insert(0, _HOST_DIR)

from PIL import Image, ImageGrab

try:
    import psutil
except Exception:
    psutil = None

from audio_capture import SystemAudioBroadcaster
from cloudflared_sidecar import CloudflaredTunnelManager
from file_transfer import FileTransferReceiver, win32_get_clipboard_image_jpeg_b64
from host_settings import HostSettings, format_device_id
from mqtt_bridge import HostAnywhereBridge
from qr_svg import render_qr_svg
from screen_capture import AdaptiveFlowController, LDF2TileEncoder, encode_ldf1_frame
from tailremote_sidecar import ensure_started_and_get_endpoints, redact_url_secret
from udp_p2p import UDPP2PEndpoint
from wechat_notifier import WeChatNotificationMonitor, send_bark_apns_push

IS_WINDOWS = sys.platform == "win32"

if IS_WINDOWS:
    user32 = ctypes.windll.user32
    kernel32 = ctypes.windll.kernel32
    try:
        ctypes.windll.shcore.SetProcessDpiAwareness(2)
    except Exception:
        try:
            user32.SetProcessDPIAware()
        except Exception:
            pass

    INPUT_MOUSE = 0
    INPUT_KEYBOARD = 1

    MOUSEEVENTF_MOVE = 0x0001
    MOUSEEVENTF_LEFTDOWN = 0x0002
    MOUSEEVENTF_LEFTUP = 0x0004
    MOUSEEVENTF_RIGHTDOWN = 0x0008
    MOUSEEVENTF_RIGHTUP = 0x0010
    MOUSEEVENTF_MIDDLEDOWN = 0x0020
    MOUSEEVENTF_MIDDLEUP = 0x0040
    MOUSEEVENTF_WHEEL = 0x0800
    MOUSEEVENTF_HWHEEL = 0x01000
    MOUSEEVENTF_ABSOLUTE = 0x8000

    KEYEVENTF_KEYUP = 0x0002
    KEYEVENTF_UNICODE = 0x0004

    ULONG_PTR = ctypes.c_size_t

    class MOUSEINPUT(ctypes.Structure):
        _fields_ = [
            ("dx", wintypes.LONG),
            ("dy", wintypes.LONG),
            ("mouseData", wintypes.DWORD),
            ("dwFlags", wintypes.DWORD),
            ("time", wintypes.DWORD),
            ("dwExtraInfo", ULONG_PTR),
        ]

    class KEYBDINPUT(ctypes.Structure):
        _fields_ = [
            ("wVk", wintypes.WORD),
            ("wScan", wintypes.WORD),
            ("dwFlags", wintypes.DWORD),
            ("time", wintypes.DWORD),
            ("dwExtraInfo", ULONG_PTR),
        ]

    class _INPUT_UNION(ctypes.Union):
        _fields_ = [("mi", MOUSEINPUT), ("ki", KEYBDINPUT)]

    class INPUT(ctypes.Structure):
        _fields_ = [("type", wintypes.DWORD), ("u", _INPUT_UNION)]

    VK_MAP: dict[str, int] = {
        "backspace": 0x08, "tab": 0x09, "enter": 0x0D, "return": 0x0D,
        "shift": 0x10, "ctrl": 0x11, "control": 0x11, "alt": 0x12, "pause": 0x13,
        "capslock": 0x14, "esc": 0x1B, "escape": 0x1B, "space": 0x20,
        "pageup": 0x21, "pagedown": 0x22, "end": 0x23, "home": 0x24,
        "left": 0x25, "up": 0x26, "right": 0x27, "down": 0x28, "printscreen": 0x2C,
        "insert": 0x2D, "delete": 0x2E, "del": 0x2E, "win": 0x5B, "meta": 0x5B,
        "apps": 0x5D, ";": 0xBA, "=": 0xBB, ",": 0xBC, "-": 0xBD,
        ".": 0xBE, "/": 0xBF, "`": 0xC0, "[": 0xDB, "\\": 0xDC, "]": 0xDD, "'": 0xDE,
    }
    for _i in range(1, 13):
        VK_MAP[f"f{_i}"] = 0x70 + (_i - 1)


def get_screen_and_cursor() -> tuple[int, int, float, float]:
    if not IS_WINDOWS:
        return (1440, 900, 0.5, 0.5)
    w = max(1, int(user32.GetSystemMetrics(0)))
    h = max(1, int(user32.GetSystemMetrics(1)))
    pt = wintypes.POINT()
    if user32.GetCursorPos(ctypes.byref(pt)):
        nx = min(1.0, max(0.0, pt.x / w))
        ny = min(1.0, max(0.0, pt.y / h))
    else:
        nx, ny = 0.5, 0.5
    return (w, h, nx, ny)


def win32_send_inputs(items: list) -> None:
    if not IS_WINDOWS or not items:
        return
    arr = (INPUT * len(items))(*items)
    user32.SendInput(len(items), arr, ctypes.sizeof(INPUT))


def win32_move_relative(dx: float, dy: float) -> None:
    if not IS_WINDOWS:
        return
    pt = wintypes.POINT()
    if user32.GetCursorPos(ctypes.byref(pt)):
        w = max(1, int(user32.GetSystemMetrics(0)))
        h = max(1, int(user32.GetSystemMetrics(1)))
        nx = min(w - 1, max(0, int(round(pt.x + dx))))
        ny = min(h - 1, max(0, int(round(pt.y + dy))))
        user32.SetCursorPos(nx, ny)


def win32_move_absolute(nx: float, ny: float) -> None:
    if not IS_WINDOWS:
        return
    cx = min(1.0, max(0.0, nx))
    cy = min(1.0, max(0.0, ny))
    w = max(1, int(user32.GetSystemMetrics(0)))
    h = max(1, int(user32.GetSystemMetrics(1)))
    px = min(w - 1, max(0, int(round(cx * (w - 1)))))
    py = min(h - 1, max(0, int(round(cy * (h - 1)))))
    user32.SetCursorPos(px, py)
    ax = int(cx * 65535)
    ay = int(cy * 65535)
    inp = INPUT(type=INPUT_MOUSE)
    inp.u.mi = MOUSEINPUT(dx=ax, dy=ay, mouseData=0, dwFlags=MOUSEEVENTF_MOVE | MOUSEEVENTF_ABSOLUTE, time=0, dwExtraInfo=0)
    win32_send_inputs([inp])


def win32_lock_workstation() -> bool:
    if not IS_WINDOWS:
        return False
    try:
        return bool(user32.LockWorkStation())
    except Exception:
        return False


def win32_mouse_button(button: str, action: str) -> None:
    if not IS_WINDOWS:
        return
    btn = (button or "left").lower()
    act = (action or "click").lower()
    down_flag = {"left": MOUSEEVENTF_LEFTDOWN, "right": MOUSEEVENTF_RIGHTDOWN, "middle": MOUSEEVENTF_MIDDLEDOWN}.get(btn, MOUSEEVENTF_LEFTDOWN)
    up_flag = {"left": MOUSEEVENTF_LEFTUP, "right": MOUSEEVENTF_RIGHTUP, "middle": MOUSEEVENTF_MIDDLEUP}.get(btn, MOUSEEVENTF_LEFTUP)

    def mk(flag: int) -> INPUT:
        i = INPUT(type=INPUT_MOUSE)
        i.u.mi = MOUSEINPUT(0, 0, 0, flag, 0, 0)
        return i

    if act == "down":
        win32_send_inputs([mk(down_flag)])
    elif act == "up":
        win32_send_inputs([mk(up_flag)])
    elif act == "double_click":
        win32_send_inputs([mk(down_flag), mk(up_flag), mk(down_flag), mk(up_flag)])
    else:
        win32_send_inputs([mk(down_flag), mk(up_flag)])


def win32_scroll(dx: float, dy: float) -> None:
    if not IS_WINDOWS:
        return
    events = []
    if abs(dy) > 0.1:
        wheel_delta = int(round(dy * 3.0))
        i = INPUT(type=INPUT_MOUSE)
        i.u.mi = MOUSEINPUT(0, 0, wintypes.DWORD(wheel_delta & 0xFFFFFFFF), MOUSEEVENTF_WHEEL, 0, 0)
        events.append(i)
    if abs(dx) > 0.1:
        hwheel_delta = int(round(dx * 3.0))
        i = INPUT(type=INPUT_MOUSE)
        i.u.mi = MOUSEINPUT(0, 0, wintypes.DWORD(hwheel_delta & 0xFFFFFFFF), MOUSEEVENTF_HWHEEL, 0, 0)
        events.append(i)
    win32_send_inputs(events)


def _resolve_vk(key: str) -> tuple[int | None, bool]:
    k = key.lower()
    if k in VK_MAP:
        return (VK_MAP[k], False)
    shift_map = {
        "!": "1", "@": "2", "#": "3", "$": "4", "%": "5", "^": "6", "&": "7", "*": "8", "(": "9", ")": "0",
        "_": "-", "+": "=", "{": "[", "}": "]", "|": "\\", ":": ";", '"': "'", "<": ",", ">": ".", "?": "/", "~": "`",
    }
    if k in shift_map:
        base = shift_map[k]
        if base in VK_MAP:
            return (VK_MAP[base], True)
        return (ord(base.upper()), True)
    if len(k) == 1 and k.isalnum():
        return (ord(k.upper()), key.isupper())
    return (None, False)


def win32_key_event(key: str, modifiers: list[str], action: str = "tap") -> None:
    if not IS_WINDOWS or not key:
        return
    vk, needs_shift = _resolve_vk(key)
    if vk is None:
        if action != "up":
            win32_inject_unicode_text(key, submit_enter=False)
        return

    mod_set = {m.lower() for m in (modifiers or [])}
    if needs_shift and action == "tap":
        mod_set.add("shift")
    mod_vks = [VK_MAP[m] for m in ("ctrl", "alt", "shift", "win") if m in mod_set and m in VK_MAP]

    def kb(code: int, up: bool = False) -> INPUT:
        i = INPUT(type=INPUT_KEYBOARD)
        i.u.ki = KEYBDINPUT(wVk=code, wScan=0, dwFlags=KEYEVENTF_KEYUP if up else 0, time=0, dwExtraInfo=0)
        return i

    act = (action or "tap").lower()
    if act == "down":
        seq = [kb(m, False) for m in mod_vks] + [kb(vk, False)]
    elif act == "up":
        seq = [kb(vk, True)] + [kb(m, True) for m in reversed(mod_vks)]
    else:
        seq = [kb(m, False) for m in mod_vks] + [kb(vk, False), kb(vk, True)] + [kb(m, True) for m in reversed(mod_vks)]
    win32_send_inputs(seq)


def win32_inject_unicode_text(text: str, submit_enter: bool = False) -> None:
    if not IS_WINDOWS or not text:
        return
    utf16_units = text.encode("utf-16-le")
    events = []
    for idx in range(0, len(utf16_units), 2):
        code_unit = utf16_units[idx] | (utf16_units[idx + 1] << 8)
        down = INPUT(type=INPUT_KEYBOARD)
        down.u.ki = KEYBDINPUT(wVk=0, wScan=code_unit, dwFlags=KEYEVENTF_UNICODE, time=0, dwExtraInfo=0)
        up = INPUT(type=INPUT_KEYBOARD)
        up.u.ki = KEYBDINPUT(wVk=0, wScan=code_unit, dwFlags=KEYEVENTF_UNICODE | KEYEVENTF_KEYUP, time=0, dwExtraInfo=0)
        events.extend([down, up])
    win32_send_inputs(events)
    if submit_enter:
        time.sleep(0.02)
        win32_key_event("enter", [])


def win32_list_windows() -> list[dict]:
    if not IS_WINDOWS:
        return []
    results: list[dict] = []
    fg_hwnd = user32.GetForegroundWindow()
    WNDENUMPROC = ctypes.WINFUNCTYPE(wintypes.BOOL, wintypes.HWND, wintypes.LPARAM)
    PROCESS_QUERY_LIMITED_INFORMATION = 0x1000

    def callback(hwnd: int, _lparam: int) -> bool:
        if not user32.IsWindowVisible(hwnd):
            return True
        length = user32.GetWindowTextLengthW(hwnd)
        if length <= 0:
            return True
        buf = ctypes.create_unicode_buffer(length + 1)
        user32.GetWindowTextW(hwnd, buf, length + 1)
        title = buf.value.strip()
        if not title or title in ("Program Manager", "Windows Input Experience", "Settings"):
            return True

        pid = wintypes.DWORD()
        user32.GetWindowThreadProcessId(hwnd, ctypes.byref(pid))
        proc_name = "app.exe"
        hproc = kernel32.OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, False, pid.value)
        if hproc:
            try:
                pbuf = ctypes.create_unicode_buffer(512)
                psize = wintypes.DWORD(512)
                if kernel32.QueryFullProcessImageNameW(hproc, 0, pbuf, ctypes.byref(psize)):
                    proc_name = os.path.basename(pbuf.value)
            finally:
                kernel32.CloseHandle(hproc)

        results.append({"hwnd": int(hwnd), "title": title, "processName": proc_name, "isForeground": bool(hwnd == fg_hwnd)})
        return True

    user32.EnumWindows(WNDENUMPROC(callback), 0)
    results.sort(key=lambda item: (not item["isForeground"], item["title"].lower()))
    return results[:35]


APP_QUERY_ALIASES: dict[str, tuple[str, ...]] = {
    "wechat": ("wechat", "weixin", "微信"),
    "微信": ("wechat", "weixin", "微信"),
    "chrome": ("chrome", "msedge", "edge", "浏览器"),
    "浏览器": ("chrome", "msedge", "edge", "浏览器"),
    "antigravity": ("antigravity", "code", "cursor"),
    "explorer": ("explorer", "文件资源管理器"),
    "excel": ("excel", "wps", "et.exe"),
}


def win32_focus_window(hwnd: int | None = None, title_query: str | None = None) -> str | None:
    if not IS_WINDOWS:
        return None
    windows = win32_list_windows()
    target = None
    if hwnd:
        target = next((w for w in windows if w["hwnd"] == hwnd), None)
    if target is None and title_query:
        q = title_query.strip().lower()
        terms = APP_QUERY_ALIASES.get(q, (q,))
        for term in terms:
            target = next(
                (w for w in windows if term in w["processName"].lower() or term in w["title"].lower()),
                None,
            )
            if target is not None:
                break
    if not target:
        return None
    thwnd = target["hwnd"]
    if user32.IsIconic(thwnd):
        user32.ShowWindow(thwnd, 9)
    user32.SetForegroundWindow(thwnd)
    return target["title"]


def win32_get_foreground_app() -> str:
    if not IS_WINDOWS:
        return "Desktop"
    try:
        hwnd = user32.GetForegroundWindow()
        if not hwnd:
            return "桌面待机"
        pid = wintypes.DWORD()
        user32.GetWindowThreadProcessId(hwnd, ctypes.byref(pid))
        proc_name = ""
        hproc = kernel32.OpenProcess(0x1000, False, pid.value)
        if hproc:
            try:
                pbuf = ctypes.create_unicode_buffer(512)
                psize = wintypes.DWORD(512)
                if kernel32.QueryFullProcessImageNameW(hproc, 0, pbuf, ctypes.byref(psize)):
                    proc_name = os.path.basename(pbuf.value)
            finally:
                kernel32.CloseHandle(hproc)
        low = proc_name.lower()
        friendly_map = {
            "wechat.exe": "微信",
            "weixin.exe": "微信",
            "chrome.exe": "Chrome 浏览器",
            "msedge.exe": "Edge 浏览器",
            "antigravity.exe": "Antigravity",
            "code.exe": "VS Code",
            "explorer.exe": "Windows 桌面",
            "excel.exe": "Excel",
            "winword.exe": "Word",
            "powershell.exe": "PowerShell",
            "windowsterminal.exe": "终端",
        }
        if low in friendly_map:
            return friendly_map[low]
        length = user32.GetWindowTextLengthW(hwnd)
        if length > 0:
            tbuf = ctypes.create_unicode_buffer(length + 1)
            user32.GetWindowTextW(hwnd, tbuf, length + 1)
            title = tbuf.value.strip()
            if title:
                return title[:24]
        return proc_name.replace(".exe", "") if proc_name else "Windows 桌面"
    except Exception:
        return "Windows 桌面"


def capture_preview_jpeg_sync(max_width: int = 560, quality: int = 68) -> bytes:
    """Capture a lightweight JPEG desktop preview for the V3.0 Live Workstation Home Hub."""
    try:
        img = ImageGrab.grab(all_screens=False).convert("RGB")
        w, h = img.size
        if w > max_width:
            nh = max(1, int(round(h * (max_width / float(w)))))
            img = img.resize((max_width, nh), Image.Resampling.BILINEAR)
        buf = io.BytesIO()
        img.save(buf, format="JPEG", quality=quality, optimize=True)
        return buf.getvalue()
    except Exception:
        return b""


def capture_hd_screenshot_sync(max_width: int = 2560, quality: int = 92) -> tuple[bytes, int, int]:
    """Capture a full-clarity original-resolution 4:4:4 JPEG screenshot for iPhone Photos album saving."""
    img = ImageGrab.grab(all_screens=False).convert("RGB")
    w, h = img.size
    if w > max_width:
        nh = max(1, int(round(h * (max_width / float(w)))))
        img = img.resize((max_width, nh), Image.Resampling.LANCZOS)
        w, h = img.size
    buf = io.BytesIO()
    img.save(buf, format="JPEG", quality=quality, subsampling=0, optimize=True)
    return buf.getvalue(), w, h


if psutil is not None:
    try:
        psutil.cpu_percent(interval=None)
    except Exception:
        pass


def get_system_pulse(audio_ready: bool = False) -> dict:
    cpu = 0
    mem = 0
    if psutil is not None:
        try:
            cpu = int(round(psutil.cpu_percent(interval=None)))
            mem = int(round(psutil.virtual_memory().percent))
        except Exception:
            pass
    return {
        "cpuPercent": max(0, min(100, cpu)),
        "memPercent": max(0, min(100, mem)),
        "activeApp": win32_get_foreground_app(),
        "audioReady": bool(audio_ready),
    }


def win32_set_clipboard(text: str) -> None:
    if not IS_WINDOWS or not text:
        return
    try:
        subprocess.run(["clip.exe"], input=text.encode("utf-16-le"), check=False, creationflags=0x08000000)
    except Exception:
        pass


def win32_get_clipboard() -> str:
    if not IS_WINDOWS:
        return ""
    try:
        proc = subprocess.run(
            ["powershell.exe", "-NoProfile", "-Command", "Get-Clipboard -Raw"],
            capture_output=True,
            text=True,
            encoding="utf-8",
            errors="replace",
            timeout=2.0,
            creationflags=0x08000000,
        )
        return proc.stdout or ""
    except Exception:
        return ""


def discover_host_ips() -> tuple[str, str | None]:
    lan_ip = "127.0.0.1"
    tailscale_ip: str | None = None
    try:
        s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        s.connect(("8.8.8.8", 80))
        lan_ip = s.getsockname()[0]
        s.close()
    except Exception:
        pass

    try:
        _, _, ips = socket.gethostbyname_ex(socket.gethostname())
        for ip in ips:
            if ip.startswith("127."):
                continue
            parts = [int(p) for p in ip.split(".")]
            if parts[0] == 100 and 64 <= parts[1] <= 127:
                tailscale_ip = ip
            elif lan_ip == "127.0.0.1" and (parts[0] in (10, 192) or (parts[0] == 172 and 16 <= parts[1] <= 31)):
                lan_ip = ip
    except Exception:
        pass
    return lan_ip, tailscale_ip


LDF1_MAGIC = b"LDF1"


def capture_ldf1_frame_sync(max_width: int, jpeg_quality: int, seq: int) -> tuple[bytes, bytes]:
    return encode_ldf1_frame(max_width, jpeg_quality, seq)


WS_GUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"


async def ws_read_frame(reader: asyncio.StreamReader) -> tuple[int, bytes] | None:
    hdr = await reader.readexactly(2)
    opcode = hdr[0] & 0x0F
    masked = (hdr[1] & 0x80) != 0
    length = hdr[1] & 0x7F
    if length == 126:
        length = struct.unpack(">H", await reader.readexactly(2))[0]
    elif length == 127:
        length = struct.unpack(">Q", await reader.readexactly(8))[0]
    if length > 16 * 1024 * 1024:
        raise ValueError("Frame exceeds 16 MB limit")
    mask_key = await reader.readexactly(4) if masked else b""
    payload = bytearray(await reader.readexactly(length))
    if masked:
        for i in range(length):
            payload[i] ^= mask_key[i & 3]
    return opcode, bytes(payload)


def ws_encode_frame(opcode: int, payload: bytes) -> bytes:
    n = len(payload)
    out = bytearray([0x80 | (opcode & 0x0F)])
    if n < 126:
        out.append(n)
    elif n < 65536:
        out.append(126)
        out.extend(struct.pack(">H", n))
    else:
        out.append(127)
        out.extend(struct.pack(">Q", n))
    out.extend(payload)
    return bytes(out)


class RelayClientSession:
    """State holder for an authenticated session running over the 5G WSS MQTT Relay."""

    def __init__(self, send_fn, use_ldf2: bool = False, supports_ack: bool = False) -> None:
        self.send_fn = send_fn
        self.authenticated = False
        self.last_active = time.monotonic()
        self.use_ldf2 = use_ldf2
        self.encoder = LDF2TileEncoder(tile_size=64, allow_refinement=True)
        self.flow = AdaptiveFlowController(supports_ack=supports_ack, is_relay=True, max_in_flight=3)
        self.stream_cfg = {"fps": 22 if use_ldf2 else 10, "quality": 68, "mode": "desktop", "max_width": 1440}
        self.task: asyncio.Task | None = None


class P2PClientSession:
    """State holder for a direct encrypted UDP P2P remote desktop session."""

    def __init__(self, endpoint: UDPP2PEndpoint, use_ldf2: bool = True, supports_ack: bool = True) -> None:
        self.endpoint = endpoint
        self.authenticated = False
        self.last_active = time.monotonic()
        self.use_ldf2 = use_ldf2
        self.encoder = LDF2TileEncoder(tile_size=64, allow_refinement=True)
        self.flow = AdaptiveFlowController(supports_ack=supports_ack, is_relay=False, max_in_flight=4)
        # Direct domestic P2P starts in crisp low-latency mode (typically 20-55ms RTT)
        self.flow.ewma_rtt_ms = 45.0
        self.stream_cfg = {"fps": 36, "quality": 80, "mode": "desktop", "max_width": 1920}
        self.stream_task: asyncio.Task | None = None
        self.punch_task: asyncio.Task | None = None
        self.ps_proc: asyncio.subprocess.Process | None = None


class LapDuoHostServer:
    def __init__(self, host: str, port: int, pin: str | None = None, settings: HostSettings | None = None) -> None:
        self.bind_host = host
        self.port = port
        self.host_name = socket.gethostname()
        self.lan_ip, self.tailscale_ip = discover_host_ips()
        self.settings = settings or HostSettings()
        if pin is not None:
            self.settings.update_password(pin)
        self.public_wss_url: str | None = None
        self.hevc_direct_url: str | None = None
        self.hevc_tailscale_url: str | None = None
        self.hevc_codecs: str = ""
        self.connected_clients: list[str] = []
        self.started_at = time.time()
        self.relay_sessions: dict[str, RelayClientSession] = {}
        self.p2p_sessions: dict[str, P2PClientSession] = {}
        self.bridge: HostAnywhereBridge | None = None
        self.audio = SystemAudioBroadcaster()
        self.file_rx = FileTransferReceiver()
        self._loop: asyncio.AbstractEventLoop | None = None
        self._wx_subscribers: dict[str, Callable[[dict], Awaitable[None]]] = {}
        self.wechat_monitor = WeChatNotificationMonitor(on_event=self._on_wechat_notification_threadsafe)

    def _on_wechat_notification_threadsafe(self, evt: dict) -> None:
        loop = self._loop
        if loop is not None and not loop.is_closed():
            loop.call_soon_threadsafe(lambda e=evt: asyncio.create_task(self._broadcast_wechat_notification(e)))

    async def _broadcast_wechat_notification(self, evt: dict) -> None:
        msg = {"type": "wechat_notification", **evt}
        # 1. Push to all active remote-control sessions (WS / UDP P2P / Relay)
        for sub_id, send_fn in list(self._wx_subscribers.items()):
            try:
                await send_fn(msg)
            except Exception:
                self._wx_subscribers.pop(sub_id, None)
        # 2. Push via Apple APNs (Bark) for 24/7 lock-screen / killed-app notifications!
        if self.settings.bark_push_url:
            loop = asyncio.get_running_loop()
            loop.run_in_executor(
                None,
                send_bark_apns_push,
                self.settings.bark_push_url,
                str(evt.get("sender") or "微信联系人"),
                str(evt.get("preview") or "收到新微信消息"),
            )
        # 3. Also publish to encrypted MQTT topic for in-app Home Hub listeners
        if self.bridge:
            try:
                await self.bridge.publish_wechat_notification(evt)
            except Exception:
                pass

    @property
    def device_id(self) -> str:
        return self.settings.device_id

    @property
    def formatted_id(self) -> str:
        return format_device_id(self.settings.device_id)

    def build_directory_record(self, include_preview: bool = False) -> dict:
        pulse = get_system_pulse(audio_ready=self.audio.available)
        rec = {
            "hostName": self.host_name,
            "lanIp": self.lan_ip,
            "lanPort": self.port,
            "tailscaleIp": self.tailscale_ip,
            "publicWssUrl": self.public_wss_url,
            "hevcDirectUrl": self.hevc_direct_url,
            "hevcTailscaleUrl": self.hevc_tailscale_url,
            "relayReady": True,
            "passwordRequired": bool(self.settings.access_password),
            "updatedAtEpoch": int(time.time()),
            "cpuPercent": pulse["cpuPercent"],
            "memPercent": pulse["memPercent"],
            "activeApp": pulse["activeApp"],
            "audioReady": pulse["audioReady"],
        }
        if include_preview:
            jpg = capture_preview_jpeg_sync(max_width=480, quality=62)
            if jpg:
                rec["previewJpegBase64"] = base64.b64encode(jpg).decode("ascii")
        return rec

    def pairing_uri(self) -> str:
        q_name = quote(self.host_name)
        ts_part = f"&ts={self.tailscale_ip}" if self.tailscale_ip else ""
        pw_part = f"&pin={quote(self.settings.access_password)}" if self.settings.access_password else ""
        wss_part = f"&wss={quote(self.public_wss_url)}" if self.public_wss_url else ""
        hevc_part = f"&hevc={quote(self.hevc_direct_url)}" if self.hevc_direct_url else ""
        return (
            f"lapduo://pair?id={self.device_id}&host={self.lan_ip}&port={self.port}"
            f"&name={q_name}{pw_part}{ts_part}{wss_part}{hevc_part}"
        )

    async def execute_control_message(self, msg: dict, send_json_fn) -> None:
        mtype = msg.get("type", "")
        if mtype == "pointer_move":
            win32_move_relative(float(msg.get("dx") or 0.0), float(msg.get("dy") or 0.0))
        elif mtype == "pointer_abs":
            raw_nx = msg.get("nx")
            raw_ny = msg.get("ny")
            nx = 0.5 if raw_nx is None else float(raw_nx)
            ny = 0.5 if raw_ny is None else float(raw_ny)
            win32_move_absolute(nx, ny)
            act = str(msg.get("action") or "click").lower()
            if msg.get("button") and act != "move":
                win32_mouse_button(str(msg["button"]), act)
        elif mtype == "lock_screen":
            ok = win32_lock_workstation()
            await send_json_fn({"type": "toast", "message": "电脑已锁屏" if ok else "锁屏指令执行失败"})
        elif mtype == "mouse_button":
            win32_mouse_button(str(msg.get("button") or "left"), str(msg.get("action") or "click"))
        elif mtype == "scroll":
            win32_scroll(float(msg.get("dx") or 0.0), float(msg.get("dy") or 0.0))
        elif mtype == "key_event":
            win32_key_event(str(msg.get("key") or ""), list(msg.get("modifiers") or []), str(msg.get("action") or "tap"))
        elif mtype == "inject_text":
            win32_inject_unicode_text(str(msg.get("text") or ""), submit_enter=bool(msg.get("submitEnter", True)))
        elif mtype == "list_windows":
            await send_json_fn({"type": "window_list", "windows": win32_list_windows()})
        elif mtype == "focus_window":
            focused_title = win32_focus_window(hwnd=msg.get("hwnd"), title_query=msg.get("titleQuery"))
            await send_json_fn({"type": "window_list", "windows": win32_list_windows()})
            await send_json_fn({"type": "toast", "message": f"已置顶: {focused_title[:24]}" if focused_title else "未找到匹配窗口"})
        elif mtype == "clipboard":
            text = str(msg.get("text") or "")
            if text:
                win32_set_clipboard(text)
        elif mtype == "get_clipboard":
            img_b64 = win32_get_clipboard_image_jpeg_b64()
            if img_b64:
                await send_json_fn({"type": "clipboard", "imageBase64": img_b64, "message": "已拉取电脑剪贴板图片"})
            else:
                clip = win32_get_clipboard()
                if clip:
                    await send_json_fn({"type": "clipboard", "text": clip})
                else:
                    await send_json_fn({"type": "toast", "message": "电脑剪贴板为空"})
        elif mtype == "file_transfer_chunk":
            loop = asyncio.get_running_loop()
            res = await loop.run_in_executor(None, self.file_rx.handle_chunk, msg)
            if res is not None:
                await send_json_fn({"type": "file_transfer_result", **res})
                if res.get("message"):
                    await send_json_fn({"type": "toast", "message": str(res["message"])})
        elif mtype == "capture_hd_screenshot":
            loop = asyncio.get_running_loop()
            jpg, sw, sh = await loop.run_in_executor(None, capture_hd_screenshot_sync)
            await send_json_fn(
                {
                    "type": "hd_screenshot",
                    "imageBase64": base64.b64encode(jpg).decode("ascii"),
                    "screenWidth": sw,
                    "screenHeight": sh,
                }
            )
        elif mtype == "bark_config":
            raw_url = str(msg.get("barkUrl") or "")
            saved = self.settings.update_bark_url(raw_url)
            if saved and bool(msg.get("testPush")):
                loop = asyncio.get_running_loop()
                ok, detail = await loop.run_in_executor(
                    None,
                    send_bark_apns_push,
                    saved,
                    "折本微信锁屏通知",
                    "绑定成功！电脑微信收到新消息将秒推到 iPhone 锁屏，点通知直达微信。",
                )
                await send_json_fn(
                    {
                        "type": "bark_result",
                        "ok": ok,
                        "barkConfigured": True,
                        "message": "锁屏测试通知已发送，请看手机顶部/锁屏" if ok else f"Bark 推送失败: {detail}",
                    }
                )
            else:
                await send_json_fn(
                    {
                        "type": "bark_result",
                        "ok": True,
                        "barkConfigured": bool(saved),
                        "message": "已绑定 Bark 锁屏通知" if saved else "已清除 Bark 锁屏通知",
                    }
                )
        elif mtype == "ping":
            await send_json_fn({"type": "pong", "clientTs": msg.get("clientTs")})

    async def handle_relay_message(self, session_id: str, msg: dict, send_reply_bytes) -> None:
        async def send_json_reply(obj: dict) -> None:
            await send_reply_bytes(json.dumps(obj, ensure_ascii=False).encode("utf-8"))

        sess = self.relay_sessions.get(session_id)
        mtype = msg.get("type", "")

        if mtype == "discover":
            from mqtt_bridge import seal_directory_record
            sealed = seal_directory_record(self.build_directory_record(include_preview=False), self.device_id)
            await send_reply_bytes(sealed)
            return

        if mtype == "live_preview":
            from mqtt_bridge import seal_directory_record
            loop = asyncio.get_running_loop()
            rec = await loop.run_in_executor(None, self.build_directory_record, True)
            sealed = seal_directory_record(rec, self.device_id)
            await send_reply_bytes(sealed)
            return

        if mtype == "set_bark_remote":
            # Allow Home Hub to sync Bark URL even before opening a full remote desktop session (auth checked!)
            pw = str(msg.get("pin") or "").strip()
            tok = str(msg.get("deviceToken") or "").strip()
            if not self.settings.verify_credentials(pw, tok):
                await send_json_reply({"type": "bark_result", "ok": False, "message": "鉴权未通过"})
                return
            saved = self.settings.update_bark_url(str(msg.get("barkUrl") or ""))
            if saved and bool(msg.get("testPush")):
                loop = asyncio.get_running_loop()
                ok, detail = await loop.run_in_executor(
                    None,
                    send_bark_apns_push,
                    saved,
                    "折本微信锁屏通知",
                    "绑定成功！电脑微信来新消息会秒推到 iPhone 锁屏，点通知直接打开折本切到微信。",
                )
                await send_json_reply(
                    {
                        "type": "bark_result",
                        "ok": ok,
                        "barkConfigured": True,
                        "message": "锁屏测试通知已发送" if ok else f"Bark 推送失败: {detail}",
                    }
                )
            else:
                await send_json_reply(
                    {
                        "type": "bark_result",
                        "ok": True,
                        "barkConfigured": bool(saved),
                        "message": "已同步 Bark 配置" if saved else "已关闭 Bark 锁屏推送",
                    }
                )
            return

        if mtype == "p2p_offer":
            await self._handle_p2p_offer(session_id, msg, send_json_reply)
            return

        if mtype == "auth":
            pw = str(msg.get("pin") or "").strip()
            tok = str(msg.get("deviceToken") or "").strip()
            if self.settings.verify_credentials(pw, tok):
                if sess and sess.task:
                    sess.task.cancel()
                caps = {str(c).lower() for c in (msg.get("capabilities") or [])}
                use_ldf2 = "ldf2_tiles" in caps
                supports_ack = "frame_ack" in caps
                sess = RelayClientSession(send_reply_bytes, use_ldf2=use_ldf2, supports_ack=supports_ack)
                sess.authenticated = True
                sess.stream_cfg["fps"] = min(26 if use_ldf2 else 14, max(6, int(msg.get("fps") or (22 if use_ldf2 else 10))))
                sess.stream_cfg["quality"] = min(84, max(50, int(msg.get("quality") or 68)))
                sess.stream_cfg["mode"] = str(msg.get("mode") or "desktop")
                self.relay_sessions[session_id] = sess

                issued = tok if (tok and self.settings.verify_credentials("", tok)) else self.settings.issue_trusted_token()
                sw, sh, cnx, cny = get_screen_and_cursor()
                await send_json_reply(
                    {
                        "type": "auth_result",
                        "ok": True,
                        "hostName": self.host_name,
                        "deviceCode": self.device_id,
                        "trustedDeviceToken": issued,
                        "hevcDirectUrl": self.hevc_direct_url,
                        "hevcTailscaleUrl": self.hevc_tailscale_url,
                        "hevcCodec": self.hevc_codecs or None,
                        "screenWidth": sw,
                        "screenHeight": sh,
                        "cursorNx": cnx,
                        "cursorNy": cny,
                        "audioReady": self.audio.available,
                        "monitors": [{"id": 0, "name": "主显示器 Primary", "width": sw, "height": sh, "isPrimary": True}],
                        "message": "Connected via Anywhere Relay (LDF2)" if use_ldf2 else "Connected via Anywhere Relay",
                    }
                )

                async def relay_frame_pump(rs: RelayClientSession, sid: str) -> None:
                    loop = asyncio.get_running_loop()
                    seq = 0
                    last_digest = b""
                    last_sent = 0.0
                    try:
                        while time.monotonic() - rs.last_active < 45.0:
                            if rs.stream_cfg["mode"] != "desktop":
                                await asyncio.sleep(0.15)
                                continue
                            if not rs.flow.can_send():
                                await asyncio.sleep(0.015)
                                continue
                            t0 = time.perf_counter()
                            max_w, qual, target_fps = rs.flow.recommended_params(
                                int(rs.stream_cfg["fps"]), int(rs.stream_cfg["quality"])
                            )
                            next_seq = seq + 1
                            if rs.use_ldf2:
                                blob = await loop.run_in_executor(None, rs.encoder.encode_next, max_w, qual, next_seq)
                                if blob is not None:
                                    seq = next_seq
                                    rs.flow.mark_sent(seq, track_ack=(len(blob) > 24))
                                    await rs.send_fn(blob)
                            else:
                                blob, digest = await loop.run_in_executor(None, capture_ldf1_frame_sync, max_w, qual, next_seq)
                                now = time.monotonic()
                                if digest != last_digest or (now - last_sent) >= 0.8:
                                    seq = next_seq
                                    last_digest = digest
                                    last_sent = now
                                    rs.flow.mark_sent(seq)
                                    await rs.send_fn(blob)
                            dt = 1.0 / max(4, target_fps)
                            await asyncio.sleep(max(0.025, dt - (time.perf_counter() - t0)))
                    finally:
                        self.audio.unsubscribe(f"relay:{sid}")
                        self._wx_subscribers.pop(f"relay:{sid}", None)
                        self.relay_sessions.pop(sid, None)

                self._wx_subscribers[f"relay:{session_id}"] = send_json_reply
                sess.task = asyncio.create_task(relay_frame_pump(sess, session_id))
            else:
                await send_json_reply({"type": "auth_result", "ok": False, "message": "长期访问密码不匹配"})
            return

        if not sess or not sess.authenticated:
            return
        sess.last_active = time.monotonic()
        sess.send_fn = send_reply_bytes
        if mtype == "frame_ack":
            seq_val = int(msg.get("seq") or 0)
            if seq_val > 0:
                sess.flow.on_ack(seq_val)
        elif mtype == "request_keyframe":
            sess.encoder.request_keyframe()
        elif mtype == "audio_config":
            sub_key = f"relay:{session_id}"
            if bool(msg.get("enabled")):
                loop = asyncio.get_running_loop()
                async def _send_relay_audio(blob: bytes, rs: RelayClientSession = sess) -> None:
                    try:
                        await rs.send_fn(blob)
                    except Exception:
                        self.audio.unsubscribe(sub_key)
                ok = self.audio.subscribe(sub_key, loop, lambda b: asyncio.create_task(_send_relay_audio(b)))
                await send_json_reply({"type": "toast", "message": "电脑声音已开启" if ok else "当前电脑无可用音频输出设备"})
            else:
                self.audio.unsubscribe(sub_key)
        elif mtype == "wechat_notify_config":
            sub_key = f"relay:{session_id}"
            if bool(msg.get("enabled", True)):
                self._wx_subscribers[sub_key] = send_json_reply
            else:
                self._wx_subscribers.pop(sub_key, None)
        elif mtype == "stream_config":
            sess.stream_cfg["fps"] = min(26 if sess.use_ldf2 else 14, int(msg.get("fps") or 20))
            sess.stream_cfg["quality"] = min(86, int(msg.get("quality") or 68))
            sess.stream_cfg["mode"] = str(msg.get("mode") or "desktop")
            preset = str(msg.get("preset") or "").lower()
            if preset in ("auto", "smooth", "hd"):
                sess.flow.quality_preset = preset
                sess.encoder.request_keyframe()
        else:
            await self.execute_control_message(msg, send_json_reply)

    async def _close_p2p_session(self, session_id: str) -> None:
        self.audio.unsubscribe(f"p2p:{session_id}")
        self._wx_subscribers.pop(f"p2p:{session_id}", None)
        ps = self.p2p_sessions.pop(session_id, None)
        if ps is None:
            return
        if ps.stream_task:
            ps.stream_task.cancel()
        if ps.punch_task:
            ps.punch_task.cancel()
        if ps.ps_proc is not None and ps.ps_proc.returncode is None:
            try:
                ps.ps_proc.terminate()
            except Exception:
                pass
        await ps.endpoint.close()

    async def _handle_p2p_offer(self, session_id: str, msg: dict, send_json_reply) -> None:
        peer_pub_b64 = str(msg.get("pubKey") or "").strip()
        peer_candidates = list(msg.get("candidates") or [])
        if not peer_pub_b64 or not peer_candidates:
            await send_json_reply({"type": "p2p_answer", "ok": False, "message": "invalid_p2p_offer"})
            return

        await self._close_p2p_session(session_id)

        loop = asyncio.get_running_loop()

        def on_p2p_json(obj: dict) -> None:
            loop.create_task(self._handle_p2p_control(session_id, obj))

        def on_p2p_disconnect(_reason: str) -> None:
            loop.create_task(self._close_p2p_session(session_id))

        ep = UDPP2PEndpoint(
            is_host=True,
            session_id=session_id,
            on_binary_frame=lambda _b: None,
            on_json_message=on_p2p_json,
            on_disconnect=on_p2p_disconnect,
        )
        try:
            await ep.open(0)
            ep.set_peer_public_key(peer_pub_b64)
            host_candidates = await ep.discover_stun_candidates(timeout=2.0)
        except Exception as exc:
            await ep.close()
            await send_json_reply({"type": "p2p_answer", "ok": False, "message": str(exc)})
            return

        if not host_candidates:
            await ep.close()
            await send_json_reply({"type": "p2p_answer", "ok": False, "message": "stun_unavailable"})
            return

        ps = P2PClientSession(ep)
        self.p2p_sessions[session_id] = ps

        # Reply with host's X25519 public key + STUN candidates, then start punching simultaneously
        await send_json_reply(
            {
                "type": "p2p_answer",
                "ok": True,
                "sessionId": session_id,
                "pubKey": ep.public_key_b64,
                "candidates": host_candidates,
            }
        )

        async def run_punch() -> None:
            ok = await ep.punch(peer_candidates, timeout=5.0)
            if ok:
                print(f"  [UDP P2P 直连成功] session={session_id} peer={ep.peer_addr}", flush=True)
            else:
                await self._close_p2p_session(session_id)

        ps.punch_task = asyncio.create_task(run_punch())

    async def _handle_p2p_control(self, session_id: str, msg: dict) -> None:
        ps = self.p2p_sessions.get(session_id)
        if ps is None or ps.endpoint.closed:
            return
        ps.last_active = time.monotonic()
        mtype = msg.get("type", "")

        async def send_json(obj: dict) -> None:
            ps.endpoint.send_json(obj)

        async def ensure_p2p_powershell() -> asyncio.subprocess.Process:
            if ps.ps_proc is not None and ps.ps_proc.returncode is None:
                return ps.ps_proc
            ps.ps_proc = await asyncio.create_subprocess_exec(
                "powershell.exe", "-NoLogo", "-NoExit", "-Command", "[Console]::OutputEncoding=[System.Text.Encoding]::UTF8",
                stdin=asyncio.subprocess.PIPE, stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.STDOUT,
                cwd="D:\\" if os.path.isdir("D:\\") else None,
            )

            async def pump(proc: asyncio.subprocess.Process) -> None:
                assert proc.stdout is not None
                while not ps.endpoint.closed:
                    chunk = await proc.stdout.read(1024)
                    if not chunk:
                        break
                    ps.endpoint.send_json({"type": "terminal_output", "chunk": chunk.decode("utf-8", errors="replace")})

            asyncio.create_task(pump(ps.ps_proc))
            return ps.ps_proc

        if mtype == "auth":
            pw = str(msg.get("pin") or "").strip()
            tok = str(msg.get("deviceToken") or "").strip()
            if self.settings.verify_credentials(pw, tok):
                ps.authenticated = True
                print(f"  [UDP P2P 鉴权通过] session={session_id} client={msg.get('deviceName', 'unknown')} peer={ps.endpoint.peer_addr}", flush=True)
                caps = {str(c).lower() for c in (msg.get("capabilities") or [])}
                ps.use_ldf2 = "ldf2_tiles" in caps
                ps.flow.supports_ack = "frame_ack" in caps
                ps.encoder.request_keyframe()
                ps.stream_cfg["fps"] = int(msg.get("fps") or 30)
                ps.stream_cfg["quality"] = int(msg.get("quality") or 70)
                ps.stream_cfg["mode"] = str(msg.get("mode") or "desktop")
                issued = tok if (tok and self.settings.verify_credentials("", tok)) else self.settings.issue_trusted_token()
                sw, sh, cnx, cny = get_screen_and_cursor()
                await send_json(
                    {
                        "type": "auth_result",
                        "ok": True,
                        "hostName": self.host_name,
                        "deviceCode": self.device_id,
                        "trustedDeviceToken": issued,
                        "hevcDirectUrl": self.hevc_direct_url,
                        "hevcTailscaleUrl": self.hevc_tailscale_url,
                        "hevcCodec": self.hevc_codecs or None,
                        "screenWidth": sw,
                        "screenHeight": sh,
                        "cursorNx": cnx,
                        "cursorNy": cny,
                        "audioReady": self.audio.available,
                        "monitors": [{"id": 0, "name": "主显示器 Primary", "width": sw, "height": sh, "isPrimary": True}],
                        "message": "Connected via Domestic UDP P2P",
                    }
                )
                self._wx_subscribers[f"p2p:{session_id}"] = send_json
                if ps.stream_cfg["mode"] == "terminal":
                    await ensure_p2p_powershell()

                if ps.stream_task:
                    ps.stream_task.cancel()

                async def p2p_frame_pump() -> None:
                    loop = asyncio.get_running_loop()
                    seq = 0
                    last_digest = b""
                    last_sent = 0.0
                    try:
                        while not ps.endpoint.closed and ps.authenticated:
                            if ps.stream_cfg["mode"] != "desktop":
                                await asyncio.sleep(0.08)
                                continue
                            if not ps.flow.can_send():
                                await asyncio.sleep(0.006)
                                continue
                            t0 = time.perf_counter()
                            max_w, qual, target_fps = ps.flow.recommended_params(
                                int(ps.stream_cfg["fps"]), int(ps.stream_cfg["quality"])
                            )
                            next_seq = seq + 1
                            if ps.use_ldf2:
                                blob = await loop.run_in_executor(None, ps.encoder.encode_next, max_w, qual, next_seq)
                                if blob is not None:
                                    seq = next_seq
                                    ps.flow.mark_sent(seq, track_ack=(len(blob) > 24))
                                    await ps.endpoint.send_binary_frame_paced(blob)
                            else:
                                blob, digest = await loop.run_in_executor(None, capture_ldf1_frame_sync, max_w, qual, next_seq)
                                now = time.monotonic()
                                if digest != last_digest or (now - last_sent) >= 0.35:
                                    seq = next_seq
                                    last_digest = digest
                                    last_sent = now
                                    ps.flow.mark_sent(seq)
                                    await ps.endpoint.send_binary_frame_paced(blob)
                            dt = 1.0 / max(8, min(42, target_fps))
                            await asyncio.sleep(max(0.004, dt - (time.perf_counter() - t0)))
                    except asyncio.CancelledError:
                        pass

                ps.stream_task = asyncio.create_task(p2p_frame_pump())
            else:
                await send_json({"type": "auth_result", "ok": False, "message": "长期访问密码不匹配"})
                await self._close_p2p_session(session_id)
            return

        if not ps.authenticated:
            return
        if mtype == "frame_ack":
            seq_val = int(msg.get("seq") or 0)
            if seq_val > 0:
                ps.flow.on_ack(seq_val)
        elif mtype == "request_keyframe":
            ps.encoder.request_keyframe()
        elif mtype == "audio_config":
            sub_key = f"p2p:{session_id}"
            if bool(msg.get("enabled")):
                loop = asyncio.get_running_loop()
                ok = self.audio.subscribe(
                    sub_key,
                    loop,
                    lambda b, ep=ps.endpoint: None if ep.closed else ep.send_binary_frame(b),
                )
                await send_json({"type": "toast", "message": "电脑声音已开启" if ok else "当前电脑无可用音频输出设备"})
            else:
                self.audio.unsubscribe(sub_key)
        elif mtype == "wechat_notify_config":
            sub_key = f"p2p:{session_id}"
            if bool(msg.get("enabled", True)):
                self._wx_subscribers[sub_key] = send_json
            else:
                self._wx_subscribers.pop(sub_key, None)
        elif mtype == "stream_config":
            ps.stream_cfg["fps"] = int(msg.get("fps") or ps.stream_cfg["fps"])
            ps.stream_cfg["quality"] = int(msg.get("quality") or ps.stream_cfg["quality"])
            ps.stream_cfg["mode"] = str(msg.get("mode") or ps.stream_cfg["mode"])
            preset = str(msg.get("preset") or "").lower()
            if preset in ("auto", "smooth", "hd"):
                ps.flow.quality_preset = preset
                ps.encoder.request_keyframe()
            if ps.stream_cfg["mode"] == "terminal":
                await ensure_p2p_powershell()
            elif ps.stream_cfg["mode"] == "desktop":
                ps.encoder.request_keyframe()
        elif mtype == "terminal_input":
            proc = await ensure_p2p_powershell()
            cmd = str(msg.get("command") or "")
            if proc.stdin and cmd:
                proc.stdin.write(cmd.encode("utf-8"))
                await proc.stdin.drain()
        else:
            await self.execute_control_message(msg, send_json)

    def render_dashboard_html(self) -> bytes:
        uri = self.pairing_uri()
        qr_svg = render_qr_svg(uri, module_px=5, quiet_zone=3)
        anywhere_ok = bool(self.bridge and self.bridge.online_broker)
        status_text = (
            f"远程中继在线 ({self.bridge.online_broker})" if anywhere_ok else "局域网在线 · 正在连接异地寻址节点"
        )
        badge_color = "#22C55E" if anywhere_ok else "#FF8A00"
        pw_display = self.settings.access_password if self.settings.access_password else "（免密码 · 凭识别码直连）"
        tunnel_row = (
            f'<div class="kv"><span>Cloudflare 隧道</span><code>{self.public_wss_url}</code></div>'
            if self.public_wss_url
            else ""
        )
        html = f"""<!doctype html>
<html lang="zh-CN">
<head>
<meta charset="utf-8"/>
<meta name="viewport" content="width=device-width,initial-scale=1"/>
<title>折本 LapDuo 被控端 — {self.formatted_id}</title>
<style>
  :root {{ color-scheme: dark; }}
  * {{ box-sizing: border-box; margin: 0; padding: 0; }}
  body {{
    font-family: "Segoe UI", system-ui, sans-serif;
    background: #0D0F14; color: #F1F5F9;
    min-height: 100vh; display: flex; align-items: center; justify-content: center; padding: 18px;
  }}
  .card {{
    width: 100%; max-width: 620px; background: #161922;
    border: 1px solid rgba(255,255,255,0.10); border-radius: 20px; padding: 26px;
    box-shadow: 0 24px 60px rgba(0,0,0,0.55);
  }}
  .hdr {{ display: flex; align-items: center; justify-content: space-between; margin-bottom: 20px; }}
  .title {{ font-size: 20px; font-weight: 700; }}
  .sub {{ font-size: 12px; color: #94A3B8; margin-top: 3px; }}
  .pill {{
    font-size: 12px; font-weight: 600; padding: 5px 12px; border-radius: 999px;
    background: rgba(255,255,255,0.05); color: {badge_color}; border: 1px solid {badge_color}55;
  }}
  .hero {{ display: grid; grid-template-columns: 1fr 1fr; gap: 14px; margin-bottom: 18px; }}
  .box {{ background: #0D0F14; border: 1px solid rgba(255,255,255,0.10); border-radius: 14px; padding: 16px; }}
  .lbl {{ font-size: 12px; color: #94A3B8; margin-bottom: 6px; }}
  .id-val {{ font-family: Consolas, monospace; font-size: 28px; font-weight: 700; color: #FFFFFF; letter-spacing: 2px; }}
  .pw-val {{ font-family: Consolas, monospace; font-size: 20px; font-weight: 700; color: #FF8A00; }}
  .row {{ display: grid; grid-template-columns: auto 1fr; gap: 20px; align-items: center; margin-top: 14px; }}
  .qr {{ background: #fff; padding: 8px; border-radius: 14px; display: flex; }}
  .kv {{ display: flex; justify-content: space-between; font-size: 12.5px; padding: 7px 0; border-bottom: 1px solid rgba(255,255,255,0.06); }}
  .kv span {{ color: #94A3B8; }}
  .kv code {{ font-family: Consolas, monospace; color: #38BDF8; }}
  form {{ display: flex; gap: 8px; margin-top: 14px; }}
  input {{
    flex: 1; background: #0D0F14; border: 1px solid rgba(255,255,255,0.14); border-radius: 9px;
    padding: 8px 12px; color: #fff; font-size: 13px;
  }}
  button {{
    background: #FF8A00; color: #000; font-weight: 700; border: none; border-radius: 9px;
    padding: 8px 14px; cursor: pointer; font-size: 13px;
  }}
</style>
</head>
<body>
  <div class="card">
    <div class="hdr">
      <div>
        <div class="title">折本 LapDuo · 远程控制本机</div>
        <div class="sub">本机识别码永久固定 · 手机绑定一次后随时随地一键免验证码远控</div>
      </div>
      <div class="pill">{status_text}</div>
    </div>
    <div class="hero">
      <div class="box">
        <div class="lbl">本机识别码（永久不变）</div>
        <div class="id-val">{self.formatted_id}</div>
      </div>
      <div class="box">
        <div class="lbl">长期访问密码（留空则免密）</div>
        <div class="pw-val">{pw_display}</div>
      </div>
    </div>
    <div class="row">
      <div class="qr">{qr_svg}</div>
      <div>
        <div class="kv"><span>电脑名称</span><code>{self.host_name}</code></div>
        <div class="kv"><span>局域网直连</span><code>{self.lan_ip}:{self.port}</code></div>
        <div class="kv"><span>已绑定免密设备数</span><code>{len(self.settings.trusted_token_hashes)} 台</code></div>
        {tunnel_row}
        <form method="POST" action="/api/password">
          <input name="password" placeholder="设置新的长期密码（留空保存 = 免密码直连）" value="{self.settings.access_password}"/>
          <button type="submit">保存设置</button>
        </form>
        <form method="POST" action="/api/bark" style="margin-top:10px;">
          <input name="barkUrl" placeholder="粘贴 Bark 推送链接（如 https://api.day.app/你的Key）实现锁屏秒推微信" value="{'已配置 Bark（重新粘贴可替换，留空清除）' if self.settings.bark_push_url else ''}"/>
          <button type="submit">绑定并测试</button>
        </form>
      </div>
    </div>
  </div>
</body>
</html>"""
        return html.encode("utf-8")

    async def handle_connection(self, reader: asyncio.StreamReader, writer: asyncio.StreamWriter) -> None:
        try:
            raw_head = await asyncio.wait_for(reader.readuntil(b"\r\n\r\n"), timeout=10.0)
        except Exception:
            writer.close()
            return

        head_text = raw_head.decode("latin-1", errors="replace")
        lines = head_text.split("\r\n")
        req_parts = lines[0].split(" ")
        method = req_parts[0].upper() if req_parts else "GET"
        path = req_parts[1] if len(req_parts) >= 2 else "/"
        headers: dict[str, str] = {}
        for line in lines[1:]:
            if ":" in line:
                k, v = line.split(":", 1)
                headers[k.strip().lower()] = v.strip()

        if headers.get("upgrade", "").lower() == "websocket":
            await self._handle_websocket(reader, writer, headers)
            return

        if method == "POST" and path.startswith("/api/password"):
            clen = int(headers.get("content-length", "0"))
            form_raw = (await reader.readexactly(clen)).decode("utf-8", errors="replace") if clen > 0 else ""
            parsed = parse_qs(form_raw)
            new_pw = parsed.get("password", [""])[0]
            self.settings.update_password(new_pw)
            if self.bridge:
                asyncio.create_task(self.bridge.publish_directory_now())
            resp = b"HTTP/1.1 303 See Other\r\nLocation: /\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
            writer.write(resp)
            await writer.drain()
            writer.close()
            return

        if method == "POST" and path.startswith("/api/bark"):
            clen = int(headers.get("content-length", "0"))
            raw_body = (await reader.readexactly(clen)).decode("utf-8", errors="replace") if clen > 0 else ""
            is_json = "application/json" in headers.get("content-type", "").lower()
            if is_json:
                try:
                    j = json.loads(raw_body)
                except Exception:
                    j = {}
                raw_url = str(j.get("barkUrl") or "")
                want_test = bool(j.get("testPush", True))
                saved = self.settings.update_bark_url(raw_url)
                ok = True
                detail = "ok"
                if saved and want_test:
                    loop = asyncio.get_running_loop()
                    ok, detail = await loop.run_in_executor(
                        None,
                        send_bark_apns_push,
                        saved,
                        "折本微信锁屏通知",
                        "绑定成功！电脑微信来新消息会秒推到 iPhone 锁屏，点通知直接打开折本切到微信。",
                    )
                body = json.dumps(
                    {
                        "ok": ok,
                        "barkConfigured": bool(saved),
                        "message": ("测试锁屏通知已发送" if ok else f"推送失败: {detail}") if saved else "已清除 Bark 配置",
                    },
                    ensure_ascii=False,
                ).encode("utf-8")
                resp = (
                    f"HTTP/1.1 200 OK\r\nContent-Type: application/json; charset=utf-8\r\nContent-Length: {len(body)}\r\n"
                    "Cache-Control: no-store\r\nConnection: close\r\n\r\n"
                ).encode("ascii") + body
                writer.write(resp)
                await writer.drain()
                writer.close()
                return
            parsed = parse_qs(raw_body)
            raw_url = parsed.get("barkUrl", [""])[0]
            if not raw_url.startswith("已配置"):
                saved = self.settings.update_bark_url(raw_url)
                if saved:
                    loop = asyncio.get_running_loop()
                    loop.run_in_executor(
                        None,
                        send_bark_apns_push,
                        saved,
                        "折本微信锁屏通知",
                        "绑定成功！电脑微信来新消息会秒推到 iPhone 锁屏，点通知直接打开折本切到微信。",
                    )
            resp = b"HTTP/1.1 303 See Other\r\nLocation: /\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
            writer.write(resp)
            await writer.drain()
            writer.close()
            return

        if path.startswith("/api/preview"):
            loop = asyncio.get_running_loop()
            jpg = await loop.run_in_executor(None, capture_preview_jpeg_sync, 640, 72)
            resp = (
                f"HTTP/1.1 200 OK\r\nContent-Type: image/jpeg\r\nContent-Length: {len(jpg)}\r\n"
                "Cache-Control: no-store\r\nConnection: close\r\n\r\n"
            ).encode("ascii") + jpg
            writer.write(resp)
            await writer.drain()
            writer.close()
            return

        if path.startswith("/api/wechat-test"):
            evt = self.wechat_monitor.emit_test_notification()
            body = json.dumps({"ok": True, "event": evt}, ensure_ascii=False).encode("utf-8")
            resp = (
                f"HTTP/1.1 200 OK\r\nContent-Type: application/json; charset=utf-8\r\nContent-Length: {len(body)}\r\n"
                "Cache-Control: no-store\r\nConnection: close\r\n\r\n"
            ).encode("ascii") + body
            writer.write(resp)
            await writer.drain()
            writer.close()
            return

        if path.startswith("/api/status"):
            w, h, _, _ = get_screen_and_cursor()
            pulse = get_system_pulse(audio_ready=self.audio.available)
            body = json.dumps(
                {
                    "ok": True,
                    "hostVersion": "3.2.0",
                    "barkConfigured": bool(self.settings.bark_push_url),
                    "hostName": self.host_name,
                    "deviceId": self.device_id,
                    "formattedId": self.formatted_id,
                    "lanIp": self.lan_ip,
                    "tailscaleIp": self.tailscale_ip,
                    "publicWssUrl": self.public_wss_url,
                    "hevcActive": bool(self.hevc_direct_url or self.hevc_tailscale_url),
                    "hevcCodecs": self.hevc_codecs,
                    "p2pReady": True,
                    "p2pSessions": len(self.p2p_sessions),
                    "anywhereBroker": self.bridge.online_broker if self.bridge else None,
                    "passwordRequired": bool(self.settings.access_password),
                    "port": self.port,
                    "screenWidth": w,
                    "screenHeight": h,
                    "cpuPercent": pulse["cpuPercent"],
                    "memPercent": pulse["memPercent"],
                    "activeApp": pulse["activeApp"],
                    "audioReady": pulse["audioReady"],
                },
                ensure_ascii=False,
            ).encode("utf-8")
            ctype = "application/json; charset=utf-8"
        else:
            body = self.render_dashboard_html()
            ctype = "text/html; charset=utf-8"

        resp = (
            f"HTTP/1.1 200 OK\r\nContent-Type: {ctype}\r\nContent-Length: {len(body)}\r\n"
            "Cache-Control: no-store\r\nConnection: close\r\n\r\n"
        ).encode("ascii") + body
        writer.write(resp)
        await writer.drain()
        writer.close()

    async def _handle_websocket(self, reader: asyncio.StreamReader, writer: asyncio.StreamWriter, headers: dict[str, str]) -> None:
        ws_key = headers.get("sec-websocket-key", "")
        accept = base64.b64encode(hashlib.sha1((ws_key + WS_GUID).encode("ascii")).digest()).decode("ascii")
        writer.write(
            (
                "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
                f"Sec-WebSocket-Accept: {accept}\r\n\r\n"
            ).encode("ascii")
        )
        await writer.drain()

        write_lock = asyncio.Lock()
        authenticated = False
        client_label = "iPhone Duo"
        ws_audio_sub_id = f"ws:{id(writer)}"
        use_ldf2 = False
        is_tunneled = any(k in headers for k in ("x-forwarded-for", "cf-connecting-ip", "x-forwarded-host"))
        ldf2_encoder = LDF2TileEncoder(tile_size=64)
        flow = AdaptiveFlowController(supports_ack=False, is_relay=False, max_in_flight=4)
        if is_tunneled:
            # Cloudflare tunnel starts crisp 1600px while measuring live RTT
            flow.ewma_rtt_ms = 140.0
        stream_cfg = {"fps": 36, "quality": 80, "mode": "desktop", "max_width": 1920}
        stop_event = asyncio.Event()
        ps_proc: asyncio.subprocess.Process | None = None

        async def send_json(obj: dict) -> None:
            raw = json.dumps(obj, ensure_ascii=False).encode("utf-8")
            async with write_lock:
                writer.write(ws_encode_frame(0x1, raw))
                await writer.drain()

        async def send_binary(blob: bytes) -> None:
            async with write_lock:
                writer.write(ws_encode_frame(0x2, blob))
                await writer.drain()

        async def ensure_powershell() -> asyncio.subprocess.Process:
            nonlocal ps_proc
            if ps_proc is not None and ps_proc.returncode is None:
                return ps_proc
            ps_proc = await asyncio.create_subprocess_exec(
                "powershell.exe", "-NoLogo", "-NoExit", "-Command", "[Console]::OutputEncoding=[System.Text.Encoding]::UTF8",
                stdin=asyncio.subprocess.PIPE, stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.STDOUT,
                cwd="D:\\" if os.path.isdir("D:\\") else None,
            )

            async def pump_stdout(proc: asyncio.subprocess.Process) -> None:
                assert proc.stdout is not None
                while not stop_event.is_set():
                    chunk = await proc.stdout.read(1024)
                    if not chunk:
                        break
                    try:
                        await send_json({"type": "terminal_output", "chunk": chunk.decode("utf-8", errors="replace")})
                    except Exception:
                        break

            asyncio.create_task(pump_stdout(ps_proc))
            return ps_proc

        async def desktop_stream_loop() -> None:
            loop = asyncio.get_running_loop()
            seq = 0
            last_digest = b""
            last_forced_ts = 0.0
            while not stop_event.is_set():
                if not authenticated or stream_cfg["mode"] != "desktop":
                    await asyncio.sleep(0.08)
                    continue
                if not flow.can_send():
                    await asyncio.sleep(0.008)
                    continue
                t0 = time.perf_counter()
                max_w, qual, target_fps = flow.recommended_params(int(stream_cfg["fps"]), int(stream_cfg["quality"]))
                try:
                    next_seq = seq + 1
                    if use_ldf2:
                        frame_bytes = await loop.run_in_executor(None, ldf2_encoder.encode_next, max_w, qual, next_seq)
                        if frame_bytes is not None:
                            seq = next_seq
                            flow.mark_sent(seq, track_ack=(len(frame_bytes) > 24))
                            await send_binary(frame_bytes)
                    else:
                        frame_bytes, digest = await loop.run_in_executor(None, capture_ldf1_frame_sync, max_w, qual, next_seq)
                        now = time.monotonic()
                        if digest != last_digest or (now - last_forced_ts) >= 0.35:
                            seq = next_seq
                            last_digest = digest
                            last_forced_ts = now
                            flow.mark_sent(seq)
                            await send_binary(frame_bytes)
                except Exception:
                    await asyncio.sleep(0.15)
                target_dt = 1.0 / max(5, min(40, target_fps))
                await asyncio.sleep(max(0.006, target_dt - (time.perf_counter() - t0)))

        streamer_task = asyncio.create_task(desktop_stream_loop())

        try:
            while not stop_event.is_set():
                frame = await ws_read_frame(reader)
                if frame is None:
                    break
                opcode, payload = frame
                if opcode == 0x8:
                    break
                if opcode == 0x9:
                    async with write_lock:
                        writer.write(ws_encode_frame(0xA, payload))
                        await writer.drain()
                    continue
                if opcode != 0x1:
                    continue

                msg = json.loads(payload.decode("utf-8"))
                mtype = msg.get("type", "")

                if mtype == "auth":
                    provided_pw = str(msg.get("pin") or "").strip()
                    provided_tok = str(msg.get("deviceToken") or "").strip()
                    if self.settings.verify_credentials(provided_pw, provided_tok):
                        authenticated = True
                        client_label = str(msg.get("deviceName") or "iPhone Duo")
                        caps = {str(c).lower() for c in (msg.get("capabilities") or [])}
                        use_ldf2 = "ldf2_tiles" in caps
                        flow.supports_ack = "frame_ack" in caps
                        ldf2_encoder.request_keyframe()
                        self.connected_clients.append(client_label)
                        stream_cfg["fps"] = int(msg.get("fps") or (30 if use_ldf2 else 22))
                        stream_cfg["quality"] = int(msg.get("quality") or 68)
                        stream_cfg["mode"] = str(msg.get("mode") or "desktop")
                        issued_token = (
                            provided_tok
                            if (provided_tok and self.settings.verify_credentials("", provided_tok))
                            else self.settings.issue_trusted_token()
                        )
                        sw, sh, cnx, cny = get_screen_and_cursor()
                        await send_json(
                            {
                                "type": "auth_result",
                                "ok": True,
                                "hostName": self.host_name,
                                "deviceCode": self.device_id,
                                "trustedDeviceToken": issued_token,
                                "hevcDirectUrl": self.hevc_direct_url,
                                "hevcTailscaleUrl": self.hevc_tailscale_url,
                                "hevcCodec": self.hevc_codecs or None,
                                "screenWidth": sw,
                                "screenHeight": sh,
                                "cursorNx": cnx,
                                "cursorNy": cny,
                                "audioReady": self.audio.available,
                                "monitors": [{"id": 0, "name": "主显示器 Primary", "width": sw, "height": sh, "isPrimary": True}],
                                "message": "Connected (LDF2)" if use_ldf2 else "Connected",
                            }
                        )
                        self._wx_subscribers[ws_audio_sub_id] = send_json
                        if stream_cfg["mode"] == "terminal":
                            await ensure_powershell()
                    else:
                        await send_json(
                            {
                                "type": "auth_result",
                                "ok": False,
                                "message": "长期访问密码不匹配，请核对电脑端显示的长期密码",
                            }
                        )
                        break
                    continue

                if not authenticated:
                    continue

                if mtype == "frame_ack":
                    seq_val = int(msg.get("seq") or 0)
                    if seq_val > 0:
                        flow.on_ack(seq_val)
                elif mtype == "request_keyframe":
                    ldf2_encoder.request_keyframe()
                elif mtype == "audio_config":
                    if bool(msg.get("enabled")):
                        loop = asyncio.get_running_loop()
                        async def _send_ws_audio(blob: bytes) -> None:
                            try:
                                if not stop_event.is_set():
                                    await send_binary(blob)
                            except Exception:
                                self.audio.unsubscribe(ws_audio_sub_id)
                        def _on_ws_audio(blob: bytes) -> None:
                            if not stop_event.is_set():
                                asyncio.create_task(_send_ws_audio(blob))
                        ok = self.audio.subscribe(ws_audio_sub_id, loop, _on_ws_audio)
                        await send_json({"type": "toast", "message": "电脑声音已开启" if ok else "当前电脑无可用音频输出设备"})
                    else:
                        self.audio.unsubscribe(ws_audio_sub_id)
                elif mtype == "wechat_notify_config":
                    if bool(msg.get("enabled", True)):
                        self._wx_subscribers[ws_audio_sub_id] = send_json
                    else:
                        self._wx_subscribers.pop(ws_audio_sub_id, None)
                elif mtype == "stream_config":
                    stream_cfg["fps"] = int(msg.get("fps") or stream_cfg["fps"])
                    stream_cfg["quality"] = int(msg.get("quality") or stream_cfg["quality"])
                    stream_cfg["mode"] = str(msg.get("mode") or stream_cfg["mode"])
                    preset = str(msg.get("preset") or "").lower()
                    if preset in ("auto", "smooth", "hd"):
                        flow.quality_preset = preset
                        ldf2_encoder.request_keyframe()
                    if stream_cfg["mode"] == "terminal":
                        await ensure_powershell()
                    elif stream_cfg["mode"] == "desktop":
                        ldf2_encoder.request_keyframe()
                elif mtype == "terminal_input":
                    proc = await ensure_powershell()
                    cmd = str(msg.get("command") or "")
                    if proc.stdin and cmd:
                        proc.stdin.write(cmd.encode("utf-8"))
                        await proc.stdin.drain()
                else:
                    await self.execute_control_message(msg, send_json)
        except (asyncio.IncompleteReadError, ConnectionResetError, BrokenPipeError):
            pass
        finally:
            stop_event.set()
            self.audio.unsubscribe(ws_audio_sub_id)
            self._wx_subscribers.pop(ws_audio_sub_id, None)
            streamer_task.cancel()
            if authenticated and client_label in self.connected_clients:
                self.connected_clients.remove(client_label)
            if ps_proc is not None and ps_proc.returncode is None:
                try:
                    ps_proc.terminate()
                    await asyncio.wait_for(ps_proc.wait(), timeout=1.5)
                except Exception:
                    pass
            try:
                writer.close()
            except Exception:
                pass


def open_app_window(url: str) -> None:
    if not IS_WINDOWS:
        return
    candidates = [
        r"C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe",
        r"C:\Program Files\Microsoft\Edge\Application\msedge.exe",
        r"C:\Program Files\Google\Chrome\Application\chrome.exe",
    ]
    for exe in candidates:
        if os.path.isfile(exe):
            subprocess.Popen([exe, f"--app={url}", "--window-size=650,560"], close_fds=True)
            return
    os.startfile(url)  # type: ignore[attr-defined]


async def async_main(args: argparse.Namespace) -> None:
    srv = LapDuoHostServer(host=args.host, port=args.port, pin=args.pin)
    srv._loop = asyncio.get_running_loop()
    srv.wechat_monitor.start()
    if not args.no_hevc:
        loop = asyncio.get_running_loop()
        tr_info = await loop.run_in_executor(None, ensure_started_and_get_endpoints, srv.lan_ip, 7444, True)
        if tr_info.get("active"):
            srv.hevc_direct_url = tr_info.get("directUrl")
            srv.hevc_tailscale_url = tr_info.get("tailscaleUrl")
            srv.hevc_codecs = str(tr_info.get("codecs") or "HEVC/H264")

    server = await asyncio.start_server(srv.handle_connection, srv.bind_host, srv.port)
    dashboard_url = f"http://127.0.0.1:{srv.port}/"

    tunnel_mgr: CloudflaredTunnelManager | None = None
    tunnel_task: asyncio.Task | None = None
    if not args.no_tunnel and srv.settings.enable_public_tunnel:
        def on_tunnel_url(wss_url: str | None) -> None:
            srv.public_wss_url = wss_url
            if wss_url:
                print(f"  [公网高速隧道已就绪 (HTTP/2)] {wss_url}", flush=True)
            if srv.bridge:
                asyncio.create_task(srv.bridge.publish_directory_now())

        tunnel_mgr = CloudflaredTunnelManager(srv.port, on_tunnel_url, auto_install=True)
        tunnel_task = asyncio.create_task(tunnel_mgr.run_forever())

    if not args.no_relay:
        srv.bridge = HostAnywhereBridge(
            device_id=srv.device_id,
            build_record_fn=srv.build_directory_record,
            on_relay_message=srv.handle_relay_message,
        )
        asyncio.create_task(srv.bridge.run_forever())

    pw_info = srv.settings.access_password if srv.settings.access_password else "免密码（凭 9 位识别码或已绑定设备直连）"
    print("=" * 64, flush=True)
    print(f"  折本 LapDuo Windows 被控端 v3.2.0 已启动 ({srv.host_name})", flush=True)
    print(f"  本机识别码 : {srv.formatted_id}  (永久固定不变)", flush=True)
    print(f"  长期访问码 : {pw_info}", flush=True)
    print(f"  局域网地址 : {srv.lan_ip}:{srv.port}", flush=True)
    if srv.hevc_direct_url or srv.hevc_tailscale_url:
        print(f"  120fps引擎 : TailRemote 已启用 ({srv.hevc_codecs}) -> {redact_url_secret(srv.hevc_direct_url or srv.hevc_tailscale_url)}", flush=True)
    print(f"  跨网加速   : 国内 UDP P2P 打洞直连 (X25519+ChaCha20) + LDF2 增量脏矩形 + 中继自动兜底", flush=True)
    print(f"  管理控制台 : {dashboard_url}", flush=True)
    print("=" * 64, flush=True)

    if args.open_ui:
        open_app_window(dashboard_url)

    try:
        async with server:
            await server.serve_forever()
    finally:
        srv.wechat_monitor.stop()
        if tunnel_task:
            tunnel_task.cancel()
        if tunnel_mgr:
            await tunnel_mgr.stop()


def main() -> None:
    parser = argparse.ArgumentParser(description="LapDuo Windows Remote Desktop & Terminal Companion Host")
    parser.add_argument("--host", default="0.0.0.0", help="Bind address (default: 0.0.0.0)")
    parser.add_argument("--port", type=int, default=9480, help="Listen port (default: 9480)")
    parser.add_argument("--pin", default=None, help="Set fixed long-term password (omit to keep saved setting)")
    parser.add_argument("--no-tunnel", action="store_true", help="Disable optional cloudflared quick tunnel")
    parser.add_argument("--no-relay", action="store_true", help="Disable cross-network MQTT directory/relay")
    parser.add_argument("--no-hevc", action="store_true", help="Disable TailRemote 120fps WebRTC sidecar")
    parser.add_argument("--open-ui", action="store_true", help="Open local status window on startup")
    args = parser.parse_args()
    try:
        asyncio.run(async_main(args))
    except KeyboardInterrupt:
        print("\n[LapDuo Host] 已安全退出。")


if __name__ == "__main__":
    main()

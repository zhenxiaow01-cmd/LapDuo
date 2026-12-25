#!/usr/bin/env python3
"""
LapDuo Windows Companion Host (`lapduo_host.py`)
================================================
Sunlogin-inspired lightweight remote desktop & terminal agent for iPhone Duo:
- Does NOT lock the physical Windows monitor (unlike Windows RDP), so you can watch/control
  Antigravity, VS Code, Chrome, or PowerShell simultaneously on PC and half-folded iPhone Duo.
- Zero external pip dependencies beyond standard Python 3.11+ and `Pillow` (`PIL.ImageGrab`).
- Single port (default `9480`) serves:
    * `GET /`           -> Dark CNC Pairing Console with scannable QR Code, LAN/Tailscale IP & 6-digit PIN
    * `GET /api/status` -> JSON host telemetry
    * `GET /ws`         -> RFC 6455 low-latency WebSocket (`LDF1` 20-byte binary JPEG desktop frames,
                           Win32 `SendInput` mouse/wheel/hotkeys, Unicode Chinese/English direct text injection,
                           window listing & foreground focus, clipboard sync, and async PowerShell terminal)
"""

from __future__ import annotations

import argparse
import asyncio
import base64
import ctypes
from ctypes import wintypes
import hashlib
import hmac
import io
import json
import os
import secrets
import socket
import struct
import subprocess
import sys
import time
from urllib.parse import quote

from PIL import Image, ImageGrab

from qr_svg import render_qr_svg

# ---------------------------------------------------------------------------
# Win32 DPI, Screen, Cursor, SendInput, Window Focus & Clipboard Bindings
# ---------------------------------------------------------------------------
IS_WINDOWS = sys.platform == "win32"

if IS_WINDOWS:
    user32 = ctypes.windll.user32
    kernel32 = ctypes.windll.kernel32
    try:
        ctypes.windll.shcore.SetProcessDpiAwareness(2)  # Per-monitor DPI aware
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
        "backspace": 0x08,
        "tab": 0x09,
        "enter": 0x0D,
        "return": 0x0D,
        "shift": 0x10,
        "ctrl": 0x11,
        "alt": 0x12,
        "esc": 0x1B,
        "escape": 0x1B,
        "space": 0x20,
        "pageup": 0x21,
        "pagedown": 0x22,
        "end": 0x23,
        "home": 0x24,
        "left": 0x25,
        "up": 0x26,
        "right": 0x27,
        "down": 0x28,
        "delete": 0x2E,
        "del": 0x2E,
        "win": 0x5B,
        ";": 0xBA,
        "=": 0xBB,
        ",": 0xBC,
        "-": 0xBD,
        ".": 0xBE,
        "/": 0xBF,
        "`": 0xC0,
        "[": 0xDB,
        "\\": 0xDC,
        "]": 0xDD,
        "'": 0xDE,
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
    ax = int(min(1.0, max(0.0, nx)) * 65535)
    ay = int(min(1.0, max(0.0, ny)) * 65535)
    inp = INPUT(type=INPUT_MOUSE)
    inp.u.mi = MOUSEINPUT(dx=ax, dy=ay, mouseData=0, dwFlags=MOUSEEVENTF_MOVE | MOUSEEVENTF_ABSOLUTE, time=0, dwExtraInfo=0)
    win32_send_inputs([inp])


def win32_mouse_button(button: str, action: str) -> None:
    if not IS_WINDOWS:
        return
    btn = (button or "left").lower()
    act = (action or "click").lower()
    down_flag = {
        "left": MOUSEEVENTF_LEFTDOWN,
        "right": MOUSEEVENTF_RIGHTDOWN,
        "middle": MOUSEEVENTF_MIDDLEDOWN,
    }.get(btn, MOUSEEVENTF_LEFTDOWN)
    up_flag = {
        "left": MOUSEEVENTF_LEFTUP,
        "right": MOUSEEVENTF_RIGHTUP,
        "middle": MOUSEEVENTF_MIDDLEUP,
    }.get(btn, MOUSEEVENTF_LEFTUP)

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
        "!": "1", "@": "2", "#": "3", "$": "4", "%": "5",
        "^": "6", "&": "7", "*": "8", "(": "9", ")": "0",
        "_": "-", "+": "=", "{": "[", "}": "]", "|": "\\",
        ":": ";", '"': "'", "<": ",", ">": ".", "?": "/", "~": "`",
    }
    if k in shift_map:
        base = shift_map[k]
        if base in VK_MAP:
            return (VK_MAP[base], True)
        return (ord(base.upper()), True)
    if len(k) == 1 and k.isalnum():
        return (ord(k.upper()), key.isupper())
    return (None, False)


def win32_key_event(key: str, modifiers: list[str]) -> None:
    if not IS_WINDOWS or not key:
        return
    vk, needs_shift = _resolve_vk(key)
    if vk is None:
        win32_inject_unicode_text(key, submit_enter=False)
        return

    mod_set = {m.lower() for m in (modifiers or [])}
    if needs_shift:
        mod_set.add("shift")

    mod_vks = [VK_MAP[m] for m in ("ctrl", "alt", "shift", "win") if m in mod_set and m in VK_MAP]

    def kb(code: int, up: bool = False) -> INPUT:
        i = INPUT(type=INPUT_KEYBOARD)
        i.u.ki = KEYBDINPUT(wVk=code, wScan=0, dwFlags=KEYEVENTF_KEYUP if up else 0, time=0, dwExtraInfo=0)
        return i

    seq = [kb(m, False) for m in mod_vks]
    seq.append(kb(vk, False))
    seq.append(kb(vk, True))
    seq.extend(kb(m, True) for m in reversed(mod_vks))
    win32_send_inputs(seq)


def win32_inject_unicode_text(text: str, submit_enter: bool = False) -> None:
    """Injects arbitrary UTF-8 Chinese/English text directly via KEYEVENTF_UNICODE, bypassing IME state."""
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

        results.append(
            {
                "hwnd": int(hwnd),
                "title": title,
                "processName": proc_name,
                "isForeground": bool(hwnd == fg_hwnd),
            }
        )
        return True

    user32.EnumWindows(WNDENUMPROC(callback), 0)
    results.sort(key=lambda item: (not item["isForeground"], item["title"].lower()))
    return results[:35]


def win32_focus_window(hwnd: int | None = None, title_query: str | None = None) -> str | None:
    if not IS_WINDOWS:
        return None
    windows = win32_list_windows()
    target = None
    if hwnd:
        target = next((w for w in windows if w["hwnd"] == hwnd), None)
    if target is None and title_query:
        q = title_query.lower()
        target = next(
            (w for w in windows if q in w["title"].lower() or q in w["processName"].lower()),
            None,
        )
    if not target:
        return None

    thwnd = target["hwnd"]
    SW_RESTORE = 9
    if user32.IsIconic(thwnd):
        user32.ShowWindow(thwnd, SW_RESTORE)
    # Tap synthetic Alt press/release trick if Windows blocks background SetForegroundWindow
    user32.SetForegroundWindow(thwnd)
    return target["title"]


def win32_set_clipboard(text: str) -> None:
    if not IS_WINDOWS or not text:
        return
    try:
        subprocess.run(
            ["clip.exe"],
            input=text.encode("utf-16-le"),
            check=False,
            creationflags=0x08000000,
        )
    except Exception:
        pass


# ---------------------------------------------------------------------------
# Network Address Discovery (LAN + Tailscale 100.64.0.0/10)
# ---------------------------------------------------------------------------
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


# ---------------------------------------------------------------------------
# Desktop Capture -> `LDF1` 20-Byte Binary Frame
# ---------------------------------------------------------------------------
LDF1_MAGIC = b"LDF1"


def capture_ldf1_frame_sync(max_width: int, jpeg_quality: int, seq: int) -> tuple[bytes, bytes]:
    """Runs in executor thread: grabs live desktop without locking physical display."""
    screen_w, screen_h, cursor_nx, cursor_ny = get_screen_and_cursor()
    shot = ImageGrab.grab()
    if shot.mode != "RGB":
        shot = shot.convert("RGB")

    if shot.width > max_width:
        ratio = max_width / shot.width
        new_size = (max_width, max(1, int(shot.height * ratio)))
        shot = shot.resize(new_size, Image.Resampling.BILINEAR)

    buf = io.BytesIO()
    shot.save(buf, format="JPEG", quality=max(25, min(92, jpeg_quality)), subsampling=1)
    jpeg_bytes = buf.getvalue()
    digest = hashlib.blake2b(jpeg_bytes, digest_size=8).digest()

    cx_u16 = min(65535, max(0, int(round(cursor_nx * 65535.0))))
    cy_u16 = min(65535, max(0, int(round(cursor_ny * 65535.0))))
    header = struct.pack(
        ">4sHHHHII",
        LDF1_MAGIC,
        min(65535, screen_w),
        min(65535, screen_h),
        cx_u16,
        cy_u16,
        seq & 0xFFFFFFFF,
        1,  # cursor visible flag
    )
    return header + jpeg_bytes, digest


# ---------------------------------------------------------------------------
# RFC 6455 Minimal Async WebSocket + HTTP Pairing Console Server
# ---------------------------------------------------------------------------
WS_GUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"


async def ws_read_frame(reader: asyncio.StreamReader) -> tuple[int, bytes] | None:
    hdr = await reader.readexactly(2)
    b0, b1 = hdr[0], hdr[1]
    opcode = b0 & 0x0F
    masked = (b1 & 0x80) != 0
    length = b1 & 0x7F
    if length == 126:
        length = struct.unpack(">H", await reader.readexactly(2))[0]
    elif length == 127:
        length = struct.unpack(">Q", await reader.readexactly(8))[0]
    if length > 16 * 1024 * 1024:
        raise ValueError("WebSocket frame exceeds 16 MB safety cap")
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


class LapDuoHostServer:
    def __init__(self, host: str, port: int, pin: str | None = None) -> None:
        self.bind_host = host
        self.port = port
        self.host_name = socket.gethostname()
        self.lan_ip, self.tailscale_ip = discover_host_ips()
        self.device_code = f"{secrets.randbelow(900000) + 100000}"
        self.pin = pin if pin else f"{secrets.randbelow(900000) + 100000}"
        self.connected_clients: list[str] = []
        self.started_at = time.time()

    def pairing_uri(self) -> str:
        q_name = quote(self.host_name)
        ts_part = f"&ts={self.tailscale_ip}" if self.tailscale_ip else ""
        return (
            f"lapduo://pair?host={self.lan_ip}&port={self.port}"
            f"&pin={self.pin}&code={self.device_code}&name={q_name}{ts_part}"
        )

    def render_dashboard_html(self) -> bytes:
        uri = self.pairing_uri()
        qr_svg = render_qr_svg(uri, module_px=6, quiet_zone=3)
        clients_badge = (
            f"已连接 ({len(self.connected_clients)}): " + ", ".join(self.connected_clients)
            if self.connected_clients
            else "在线就绪 · 等待 iPhone Duo 扫码连接"
        )
        badge_color = "#22C55E" if self.connected_clients else "#FF8A00"
        ts_row = (
            f'<div class="kv"><span>Tailscale 异地直连 IP</span><code>{self.tailscale_ip}:{self.port}</code></div>'
            if self.tailscale_ip
            else ""
        )
        html = f"""<!doctype html>
<html lang="zh-CN">
<head>
<meta charset="utf-8"/>
<meta name="viewport" content="width=device-width,initial-scale=1"/>
<meta http-equiv="refresh" content="5"/>
<title>折本 LapDuo 被控端 — {self.host_name}</title>
<style>
  :root {{ color-scheme: dark; }}
  * {{ box-sizing: border-box; margin: 0; padding: 0; }}
  body {{
    font-family: "Segoe UI", system-ui, -apple-system, sans-serif;
    background: #0B0D11; color: #F1F5F9;
    min-height: 100vh; display: flex; align-items: center; justify-content: center; padding: 20px;
  }}
  .card {{
    width: 100%; max-width: 560px; background: #141820;
    border: 1px solid rgba(255,255,255,0.10); border-radius: 20px; padding: 26px;
    box-shadow: 0 24px 60px rgba(0,0,0,0.55);
  }}
  .hdr {{ display: flex; align-items: center; justify-content: space-between; margin-bottom: 18px; }}
  .title {{ font-size: 20px; font-weight: 700; letter-spacing: 0.3px; }}
  .sub {{ font-size: 12px; color: #94A3B8; margin-top: 3px; }}
  .pill {{
    font-size: 12px; font-weight: 600; padding: 5px 12px; border-radius: 999px;
    background: rgba(255,255,255,0.06); color: {badge_color}; border: 1px solid {badge_color}55;
  }}
  .grid {{ display: grid; grid-template-columns: auto 1fr; gap: 22px; align-items: center; margin: 18px 0; }}
  .qr {{ background: #fff; padding: 8px; border-radius: 16px; display: flex; }}
  .pin-box {{
    background: #0B0D11; border: 1px solid rgba(255,138,0,0.38); border-radius: 14px;
    padding: 14px 16px; margin-bottom: 12px;
  }}
  .pin-lbl {{ font-size: 11px; color: #94A3B8; text-transform: uppercase; letter-spacing: 1px; }}
  .pin-val {{ font-family: Consolas, monospace; font-size: 30px; font-weight: 700; color: #FF8A00; letter-spacing: 4px; margin-top: 4px; }}
  .kv {{ display: flex; justify-content: space-between; font-size: 13px; padding: 7px 0; border-bottom: 1px solid rgba(255,255,255,0.06); }}
  .kv span {{ color: #94A3B8; }}
  .kv code {{ font-family: Consolas, monospace; color: #38BDF8; font-weight: 600; }}
  .uri {{
    margin-top: 14px; background: #0B0D11; padding: 10px 12px; border-radius: 10px;
    font-family: Consolas, monospace; font-size: 11.5px; color: #94A3B8; word-break: break-all;
    cursor: pointer; border: 1px solid rgba(255,255,255,0.08);
  }}
  .tip {{ font-size: 12px; color: #64748B; margin-top: 12px; line-height: 1.5; }}
</style>
</head>
<body>
  <div class="card">
    <div class="hdr">
      <div>
        <div class="title">折本 LapDuo · Windows 被控端</div>
        <div class="sub">物理屏幕不锁死 · 支持与反重力 Antigravity 同屏远程操控</div>
      </div>
      <div class="pill">{clients_badge}</div>
    </div>
    <div class="grid">
      <div class="qr">{qr_svg}</div>
      <div>
        <div class="pin-box">
          <div class="pin-lbl">6 位连接验证码 (PIN)</div>
          <div class="pin-val">{self.pin}</div>
        </div>
        <div class="kv"><span>电脑名称</span><code>{self.host_name}</code></div>
        <div class="kv"><span>局域网地址</span><code>{self.lan_ip}:{self.port}</code></div>
        {ts_row}
      </div>
    </div>
    <div class="uri" onclick="navigator.clipboard.writeText('{uri}');this.innerText='已复制配对链接: {uri}'">
      点击复制配对链接：{uri}
    </div>
    <div class="tip">
      打开 iPhone Duo 上的「折本 LapDuo」App，点击右上角「扫码秒连」对准左侧二维码即可一键进入半折叠掌上笔记本模式。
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
        path = req_parts[1] if len(req_parts) >= 2 else "/"
        headers: dict[str, str] = {}
        for line in lines[1:]:
            if ":" in line:
                k, v = line.split(":", 1)
                headers[k.strip().lower()] = v.strip()

        if headers.get("upgrade", "").lower() == "websocket":
            await self._handle_websocket(reader, writer, headers)
            return

        # Plain HTTP endpoints (`/`, `/api/status`)
        if path.startswith("/api/status"):
            w, h, _, _ = get_screen_and_cursor()
            body = json.dumps(
                {
                    "ok": True,
                    "hostName": self.host_name,
                    "lanIp": self.lan_ip,
                    "tailscaleIp": self.tailscale_ip,
                    "port": self.port,
                    "deviceCode": self.device_code,
                    "screenWidth": w,
                    "screenHeight": h,
                    "connectedCount": len(self.connected_clients),
                    "uptimeSec": round(time.time() - self.started_at, 1),
                },
                ensure_ascii=False,
            ).encode("utf-8")
            ctype = "application/json; charset=utf-8"
        else:
            body = self.render_dashboard_html()
            ctype = "text/html; charset=utf-8"

        resp = (
            f"HTTP/1.1 200 OK\r\n"
            f"Content-Type: {ctype}\r\n"
            f"Content-Length: {len(body)}\r\n"
            f"Cache-Control: no-store\r\n"
            f"Connection: close\r\n\r\n"
        ).encode("ascii") + body
        writer.write(resp)
        await writer.drain()
        writer.close()

    async def _handle_websocket(
        self,
        reader: asyncio.StreamReader,
        writer: asyncio.StreamWriter,
        headers: dict[str, str],
    ) -> None:
        ws_key = headers.get("sec-websocket-key", "")
        accept = base64.b64encode(hashlib.sha1((ws_key + WS_GUID).encode("ascii")).digest()).decode("ascii")
        handshake = (
            "HTTP/1.1 101 Switching Protocols\r\n"
            "Upgrade: websocket\r\n"
            "Connection: Upgrade\r\n"
            f"Sec-WebSocket-Accept: {accept}\r\n\r\n"
        ).encode("ascii")
        writer.write(handshake)
        await writer.drain()

        write_lock = asyncio.Lock()
        authenticated = False
        client_label = "iPhone Duo"
        stream_cfg = {"fps": 22, "quality": 68, "mode": "desktop", "max_width": 1440}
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
            shell_cmd = ["powershell.exe", "-NoLogo", "-NoExit", "-Command", "[Console]::OutputEncoding=[System.Text.Encoding]::UTF8"]
            ps_proc = await asyncio.create_subprocess_exec(
                *shell_cmd,
                stdin=asyncio.subprocess.PIPE,
                stdout=asyncio.subprocess.PIPE,
                stderr=asyncio.subprocess.STDOUT,
                cwd="D:\\" if os.path.isdir("D:\\") else None,
            )

            async def pump_stdout(proc: asyncio.subprocess.Process) -> None:
                assert proc.stdout is not None
                while not stop_event.is_set():
                    chunk = await proc.stdout.read(1024)
                    if not chunk:
                        break
                    text = chunk.decode("utf-8", errors="replace")
                    try:
                        await send_json({"type": "terminal_output", "chunk": text})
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
                t0 = time.perf_counter()
                try:
                    seq += 1
                    frame_bytes, digest = await loop.run_in_executor(
                        None,
                        capture_ldf1_frame_sync,
                        int(stream_cfg["max_width"]),
                        int(stream_cfg["quality"]),
                        seq,
                    )
                    now = time.monotonic()
                    # Send immediately if pixels changed OR every 0.35s for smooth live cursor sync
                    if digest != last_digest or (now - last_forced_ts) >= 0.35:
                        last_digest = digest
                        last_forced_ts = now
                        await send_binary(frame_bytes)
                except Exception:
                    await asyncio.sleep(0.2)

                target_dt = 1.0 / max(5, min(35, int(stream_cfg["fps"])))
                elapsed = time.perf_counter() - t0
                await asyncio.sleep(max(0.008, target_dt - elapsed))

        streamer_task = asyncio.create_task(desktop_stream_loop())

        try:
            while not stop_event.is_set():
                frame = await ws_read_frame(reader)
                if frame is None:
                    break
                opcode, payload = frame
                if opcode == 0x8:  # Close
                    break
                if opcode == 0x9:  # Ping -> Pong
                    async with write_lock:
                        writer.write(ws_encode_frame(0xA, payload))
                        await writer.drain()
                    continue
                if opcode != 0x1:
                    continue

                msg = json.loads(payload.decode("utf-8"))
                mtype = msg.get("type", "")

                if mtype == "auth":
                    provided_pin = str(msg.get("pin") or "").strip()
                    if hmac.compare_digest(provided_pin, self.pin):
                        authenticated = True
                        client_label = str(msg.get("deviceName") or "iPhone Duo")
                        self.connected_clients.append(client_label)
                        stream_cfg["fps"] = int(msg.get("fps") or 22)
                        stream_cfg["quality"] = int(msg.get("quality") or 68)
                        stream_cfg["mode"] = str(msg.get("mode") or "desktop")
                        sw, sh, _, _ = get_screen_and_cursor()
                        await send_json(
                            {
                                "type": "auth_result",
                                "ok": True,
                                "hostName": self.host_name,
                                "screenWidth": sw,
                                "screenHeight": sh,
                                "monitors": [
                                    {
                                        "id": 0,
                                        "name": "主显示器 Primary",
                                        "width": sw,
                                        "height": sh,
                                        "isPrimary": True,
                                    }
                                ],
                                "message": "Connected",
                            }
                        )
                        if stream_cfg["mode"] == "terminal":
                            await ensure_powershell()
                    else:
                        await send_json(
                            {
                                "type": "auth_result",
                                "ok": False,
                                "message": "6 位 PIN 验证码不匹配，请核对电脑端窗口显示的验证码",
                            }
                        )
                        break
                    continue

                if not authenticated:
                    continue

                if mtype == "pointer_move":
                    win32_move_relative(float(msg.get("dx") or 0.0), float(msg.get("dy") or 0.0))
                elif mtype == "pointer_abs":
                    win32_move_absolute(float(msg.get("nx") or 0.5), float(msg.get("ny") or 0.5))
                    if msg.get("button"):
                        win32_mouse_button(str(msg["button"]), str(msg.get("action") or "click"))
                elif mtype == "mouse_button":
                    win32_mouse_button(str(msg.get("button") or "left"), str(msg.get("action") or "click"))
                elif mtype == "scroll":
                    win32_scroll(float(msg.get("dx") or 0.0), float(msg.get("dy") or 0.0))
                elif mtype == "key_event":
                    win32_key_event(str(msg.get("key") or ""), list(msg.get("modifiers") or []))
                elif mtype == "inject_text":
                    win32_inject_unicode_text(
                        str(msg.get("text") or ""),
                        submit_enter=bool(msg.get("submitEnter", True)),
                    )
                elif mtype == "stream_config":
                    stream_cfg["fps"] = int(msg.get("fps") or stream_cfg["fps"])
                    stream_cfg["quality"] = int(msg.get("quality") or stream_cfg["quality"])
                    stream_cfg["mode"] = str(msg.get("mode") or stream_cfg["mode"])
                    if stream_cfg["mode"] == "terminal":
                        await ensure_powershell()
                elif mtype == "terminal_input":
                    proc = await ensure_powershell()
                    cmd = str(msg.get("command") or "")
                    if proc.stdin and cmd:
                        proc.stdin.write(cmd.encode("utf-8"))
                        await proc.stdin.drain()
                elif mtype == "list_windows":
                    await send_json({"type": "window_list", "windows": win32_list_windows()})
                elif mtype == "focus_window":
                    focused_title = win32_focus_window(
                        hwnd=msg.get("hwnd"),
                        title_query=msg.get("titleQuery"),
                    )
                    await send_json({"type": "window_list", "windows": win32_list_windows()})
                    if focused_title:
                        await send_json({"type": "toast", "message": f"已置顶: {focused_title[:24]}"})
                    else:
                        await send_json({"type": "toast", "message": "未找到匹配的电脑窗口"})
                elif mtype == "clipboard":
                    text = str(msg.get("text") or "")
                    if text:
                        win32_set_clipboard(text)
                elif mtype == "ping":
                    await send_json({"type": "pong", "clientTs": msg.get("clientTs")})

        except (asyncio.IncompleteReadError, ConnectionResetError, BrokenPipeError):
            pass
        except Exception as exc:
            print(f"[LapDuo Host] Client session ended: {exc}", flush=True)
        finally:
            stop_event.set()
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
            subprocess.Popen([exe, f"--app={url}", "--window-size=600,560"], close_fds=True)
            return
    os.startfile(url)  # type: ignore[attr-defined]


async def async_main(args: argparse.Namespace) -> None:
    srv = LapDuoHostServer(host=args.host, port=args.port, pin=args.pin)
    server = await asyncio.start_server(srv.handle_connection, srv.bind_host, srv.port)
    dashboard_url = f"http://127.0.0.1:{srv.port}/"

    print("=" * 62, flush=True)
    print(f"  折本 LapDuo Windows 被控端已启动 ({srv.host_name})", flush=True)
    print(f"  局域网连接 : {srv.lan_ip}:{srv.port}", flush=True)
    if srv.tailscale_ip:
        print(f"  Tailscale  : {srv.tailscale_ip}:{srv.port}", flush=True)
    print(f"  6 位验证码 : {srv.pin}", flush=True)
    print(f"  扫码控制台 : {dashboard_url}", flush=True)
    print(f"  配对直链   : {srv.pairing_uri()}", flush=True)
    print("=" * 62, flush=True)

    if args.open_ui:
        open_app_window(dashboard_url)

    async with server:
        await server.serve_forever()


def main() -> None:
    parser = argparse.ArgumentParser(description="LapDuo Windows Remote Desktop & Terminal Companion Host")
    parser.add_argument("--host", default="0.0.0.0", help="Bind address (default: 0.0.0.0)")
    parser.add_argument("--port", type=int, default=9480, help="Listen port (default: 9480)")
    parser.add_argument("--pin", default=None, help="Optional fixed 6-digit PIN (random if omitted)")
    parser.add_argument("--open-ui", action="store_true", help="Open compact QR pairing window on startup")
    args = parser.parse_args()
    try:
        asyncio.run(async_main(args))
    except KeyboardInterrupt:
        print("\n[LapDuo Host] 已安全退出。")


if __name__ == "__main__":
    main()

#!/usr/bin/env python3
"""
Standalone Async Remote Transport for LapDuo Desktop Client (`client_transport.py`)
===================================================================================
- Zero third-party WebSocket/MQTT dependencies (pure Python `asyncio` + `ssl` + `struct`).
- Resolves 9-digit Device IDs via encrypted MQTT directory (`broker.emqx.io` / `test.mosquitto.org`).
- Smart 4-tier route racing:
    1. Direct LAN WebSocket (`ws://<lanIp>:<port>/ws`)
    2. Tailscale WebSocket (`ws://<tailscaleIp>:<port>/ws`)
    3. Cloudflare HTTP/2 Quick Tunnel (`wss://<slug>.trycloudflare.com/ws`)
    4. NAT-proof WSS MQTT Relay (`broker.emqx.io:8084` / `test.mosquitto.org:8081`)
- Native `LDF2` dirty-tile delta + `LDF1` binary decoding with immediate `frame_ack` flow control.
"""

from __future__ import annotations

import asyncio
import base64
import hashlib
import hmac
import json
import os
from pathlib import Path
import secrets
import socket
import ssl
import struct
import sys
import threading
import time
from urllib.parse import urlparse

from PySide6.QtCore import QObject, Signal
from PySide6.QtGui import QImage

# Share `udp_p2p.py` with host/ (or bundled root in PyInstaller)
_HOST_DIR = Path(__file__).resolve().parent.parent / "host"
if _HOST_DIR.is_dir() and str(_HOST_DIR) not in sys.path:
    sys.path.insert(0, str(_HOST_DIR))
try:
    from udp_p2p import UDPP2PEndpoint
except Exception:
    UDPP2PEndpoint = None  # type: ignore[assignment,misc]

BROKERS: list[tuple[str, int, str]] = [
    ("broker.emqx.io", 8084, "/mqtt"),
    ("test.mosquitto.org", 8081, "/mqtt"),
]

LDF1_MAGIC = b"LDF1"
LDF2_MAGIC = b"LDF2"


def normalize_device_id(raw: str) -> str:
    return "".join(ch for ch in (raw or "") if ch.isdigit())


def topic_token(device_id: str) -> str:
    clean = normalize_device_id(device_id)
    return hashlib.sha256(f"lapduo-anywhere-topic-v2:{clean}".encode("utf-8")).hexdigest()[:24]


def c2h_topic(device_id: str, session_id: str) -> str:
    return f"lapduo/v2/c2h/{topic_token(device_id)}/{session_id}"


def h2c_topic(device_id: str, session_id: str) -> str:
    return f"lapduo/v2/h2c/{topic_token(device_id)}/{session_id}"


def _xor_keystream(data: bytes, key: bytes, nonce: bytes) -> bytes:
    out = bytearray(len(data))
    block_idx = 0
    offset = 0
    while offset < len(data):
        seed = key + nonce + struct.pack(">I", block_idx)
        block = hashlib.sha256(seed).digest()
        chunk = min(32, len(data) - offset)
        for i in range(chunk):
            out[offset + i] = data[offset + i] ^ block[i]
        offset += chunk
        block_idx += 1
    return bytes(out)


def open_directory_record(sealed: bytes, device_id: str) -> dict | None:
    if len(sealed) <= 28:
        return None
    clean = normalize_device_id(device_id)
    enc_key = hashlib.sha256(f"lapduo-dir-enc-v2:{clean}".encode("utf-8")).digest()
    mac_key = hashlib.sha256(f"lapduo-dir-mac-v2:{clean}".encode("utf-8")).digest()
    iv = sealed[:12]
    cipher = sealed[12:-16]
    tag = sealed[-16:]
    expected = hmac.new(mac_key, iv + cipher, hashlib.sha256).digest()[:16]
    if not hmac.compare_digest(tag, expected):
        return None
    plain = _xor_keystream(cipher, enc_key, iv)
    return json.loads(plain.decode("utf-8"))


# ---------------------------------------------------------------------------
# Minimal RFC 6455 Client WebSocket + MQTT 3.1.1 Codec
# ---------------------------------------------------------------------------
def _ws_client_frame(opcode: int, payload: bytes) -> bytes:
    mask = secrets.token_bytes(4)
    n = len(payload)
    out = bytearray([0x80 | (opcode & 0x0F)])
    if n < 126:
        out.append(0x80 | n)
    elif n < 65536:
        out.append(0x80 | 126)
        out.extend(struct.pack(">H", n))
    else:
        out.append(0x80 | 127)
        out.extend(struct.pack(">Q", n))
    out.extend(mask)
    masked = bytearray(payload)
    for i in range(n):
        masked[i] ^= mask[i & 3]
    out.extend(masked)
    return bytes(out)


async def _ws_read_frame(reader: asyncio.StreamReader) -> tuple[int, bytes]:
    hdr = await reader.readexactly(2)
    opcode = hdr[0] & 0x0F
    masked = (hdr[1] & 0x80) != 0
    length = hdr[1] & 0x7F
    if length == 126:
        length = struct.unpack(">H", await reader.readexactly(2))[0]
    elif length == 127:
        length = struct.unpack(">Q", await reader.readexactly(8))[0]
    if length > 24 * 1024 * 1024:
        raise ValueError("WebSocket frame exceeds 24 MB")
    mask_key = await reader.readexactly(4) if masked else b""
    data = bytearray(await reader.readexactly(length))
    if masked:
        for i in range(length):
            data[i] ^= mask_key[i & 3]
    return opcode, bytes(data)


async def _open_ws_client(
    url: str,
    subprotocol: str | None = None,
    timeout: float = 4.0,
) -> tuple[asyncio.StreamReader, asyncio.StreamWriter]:
    parsed = urlparse(url)
    use_ssl = parsed.scheme.lower() == "wss"
    host = parsed.hostname or ""
    port = parsed.port or (443 if use_ssl else 80)
    path = parsed.path or "/"
    if parsed.query:
        path = f"{path}?{parsed.query}"

    ssl_ctx = ssl.create_default_context() if use_ssl else None
    reader, writer = await asyncio.wait_for(
        asyncio.open_connection(host, port, ssl=ssl_ctx, server_hostname=host if use_ssl else None),
        timeout=timeout,
    )
    key = base64.b64encode(secrets.token_bytes(16)).decode("ascii")
    host_hdr = f"{host}:{port}" if parsed.port else host
    proto_hdr = f"Sec-WebSocket-Protocol: {subprotocol}\r\n" if subprotocol else ""
    req = (
        f"GET {path} HTTP/1.1\r\n"
        f"Host: {host_hdr}\r\n"
        "Upgrade: websocket\r\n"
        "Connection: Upgrade\r\n"
        f"Sec-WebSocket-Key: {key}\r\n"
        "Sec-WebSocket-Version: 13\r\n"
        f"{proto_hdr}\r\n"
    ).encode("ascii")
    writer.write(req)
    await writer.drain()
    head = await asyncio.wait_for(reader.readuntil(b"\r\n\r\n"), timeout=timeout)
    status_line = head.splitlines()[0].decode("latin-1", errors="replace")
    if "101" not in status_line:
        writer.close()
        raise RuntimeError(f"WebSocket upgrade rejected: {status_line}")
    return reader, writer


def _mqtt_varlen(n: int) -> bytes:
    out = bytearray()
    while True:
        b = n % 128
        n //= 128
        if n > 0:
            b |= 0x80
        out.append(b)
        if n == 0:
            break
    return bytes(out)


def _mqtt_connect(client_id: str, keepalive: int = 30) -> bytes:
    cid = client_id.encode("utf-8")
    vh = b"\x00\x04MQTT\x04\x02" + struct.pack(">H", keepalive) + struct.pack(">H", len(cid)) + cid
    return b"\x10" + _mqtt_varlen(len(vh)) + vh


def _mqtt_subscribe(packet_id: int, topic: str) -> bytes:
    tb = topic.encode("utf-8")
    body = struct.pack(">H", packet_id) + struct.pack(">H", len(tb)) + tb + b"\x00"
    return b"\x82" + _mqtt_varlen(len(body)) + body


def _mqtt_publish(topic: str, payload: bytes) -> bytes:
    tb = topic.encode("utf-8")
    body = struct.pack(">H", len(tb)) + tb + payload
    return b"\x30" + _mqtt_varlen(len(body)) + body


def _mqtt_decode(buf: bytes) -> list[tuple[int, str, bytes]]:
    idx = 0
    n = len(buf)
    out: list[tuple[int, str, bytes]] = []
    while idx < n:
        first = buf[idx]
        ptype = first >> 4
        flags = first & 0x0F
        idx += 1
        mult = 1
        rem = 0
        ok = False
        for _ in range(4):
            if idx >= n:
                return out
            enc = buf[idx]
            idx += 1
            rem += (enc & 0x7F) * mult
            if (enc & 0x80) == 0:
                ok = True
                break
            mult *= 128
        if not ok or idx + rem > n:
            return out
        b_start = idx
        b_end = idx + rem
        idx = b_end
        if ptype == 3 and rem >= 2:
            tlen = (buf[b_start] << 8) | buf[b_start + 1]
            cur = b_start + 2
            if cur + tlen <= b_end:
                topic = buf[cur : cur + tlen].decode("utf-8", errors="replace")
                cur += tlen
                if ((flags >> 1) & 0x03) > 0:
                    cur += 2
                out.append((3, topic, buf[cur:b_end]))
        else:
            out.append((ptype, "", buf[b_start:b_end]))
    return out


async def resolve_device_directory(device_id: str, timeout: float = 4.0) -> dict | None:
    clean = normalize_device_id(device_id)
    if len(clean) != 9:
        return None
    for host, port, path in BROKERS:
        url = f"wss://{host}:{port}{path}"
        writer: asyncio.StreamWriter | None = None
        try:
            reader, writer = await _open_ws_client(url, subprotocol="mqtt", timeout=min(3.5, timeout))
            probe_id = f"p{secrets.token_hex(4)}"
            req_topic = c2h_topic(clean, probe_id)
            resp_topic = h2c_topic(clean, probe_id)

            writer.write(_ws_client_frame(0x2, _mqtt_connect(f"ld_pc_dir_{probe_id}", keepalive=20)))
            await writer.drain()

            deadline = time.monotonic() + timeout
            while time.monotonic() < deadline:
                rem = max(0.15, deadline - time.monotonic())
                op, raw = await asyncio.wait_for(_ws_read_frame(reader), timeout=rem)
                if op == 0x8:
                    break
                if op != 0x2:
                    continue
                for ptype, topic, payload in _mqtt_decode(raw):
                    if ptype == 2:
                        writer.write(_ws_client_frame(0x2, _mqtt_subscribe(1, resp_topic)))
                        writer.write(_ws_client_frame(0x2, _mqtt_publish(req_topic, b'{"type":"discover"}')))
                        await writer.drain()
                    elif ptype == 9:
                        writer.write(_ws_client_frame(0x2, _mqtt_publish(req_topic, b'{"type":"discover"}')))
                        await writer.drain()
                    elif ptype == 3 and topic == resp_topic:
                        rec = open_directory_record(payload, clean)
                        if rec:
                            return rec
        except Exception:
            pass
        finally:
            if writer is not None:
                try:
                    writer.close()
                except Exception:
                    pass
    return None


# ---------------------------------------------------------------------------
# Qt-Bridged Async Client Controller
# ---------------------------------------------------------------------------
class LapDuoDesktopTransport(QObject):
    state_changed = Signal(str, str)  # state, detail
    auth_succeeded = Signal(dict)
    ldf2_frame = Signal(int, int, int, int, float, float, bool, list)
    ldf1_frame = Signal(int, int, float, float, object)
    audio_frame = Signal(bytes)
    windows_updated = Signal(list)
    terminal_output = Signal(str)
    clipboard_received = Signal(str)
    toast_received = Signal(str)
    stats_updated = Signal(int, int, float, str)  # fps, rtt_ms, kbps, route_label

    def __init__(self, parent: QObject | None = None) -> None:
        super().__init__(parent)
        self._loop = asyncio.new_event_loop()
        self._thread = threading.Thread(target=self._run_loop, name="LapDuoTransportLoop", daemon=True)
        self._thread.start()

        self._session_task: asyncio.Task | None = None
        self._send_queue: asyncio.Queue[dict] | None = None
        self._route_label: str = "未连接"
        self._fps_count = 0
        self._bytes_window = 0
        self._last_stat_ts = time.monotonic()
        self._last_rtt_ms = 0
        self._active = False
        self._last_move_ts = 0.0

    def _run_loop(self) -> None:
        asyncio.set_event_loop(self._loop)
        self._loop.run_forever()

    def connect_target(self, target: dict) -> None:
        asyncio.run_coroutine_threadsafe(self._start_connect(dict(target)), self._loop)

    def disconnect_session(self) -> None:
        asyncio.run_coroutine_threadsafe(self._stop_session(emit_idle=True), self._loop)

    def shutdown(self) -> None:
        try:
            fut = asyncio.run_coroutine_threadsafe(self._stop_session(emit_idle=False), self._loop)
            fut.result(timeout=1.5)
        except Exception:
            pass
        self._loop.call_soon_threadsafe(self._loop.stop)

    def send_message(self, payload: dict) -> None:
        if not self._active:
            return
        self._loop.call_soon_threadsafe(self._enqueue_nowait, payload)

    def _enqueue_nowait(self, payload: dict) -> None:
        if self._send_queue is None:
            return
        try:
            self._send_queue.put_nowait(payload)
        except asyncio.QueueFull:
            pass

    def send_pointer_abs(self, nx: float, ny: float, button: str | None = None, action: str | None = None) -> None:
        now = time.monotonic()
        if button is None and (now - self._last_move_ts) < 0.014:
            return
        self._last_move_ts = now
        msg: dict = {"type": "pointer_abs", "nx": round(min(1.0, max(0.0, nx)), 5), "ny": round(min(1.0, max(0.0, ny)), 5)}
        if button:
            msg["button"] = button
            msg["action"] = action or "click"
        self.send_message(msg)

    def send_mouse_button(self, button: str, action: str) -> None:
        self.send_message({"type": "mouse_button", "button": button, "action": action})

    def send_scroll(self, dx: float, dy: float) -> None:
        self.send_message({"type": "scroll", "dx": dx, "dy": dy})

    def send_key(self, key: str, modifiers: list[str] | None = None, action: str = "tap") -> None:
        self.send_message({"type": "key_event", "key": key, "modifiers": modifiers or [], "action": action})

    def send_inject_text(self, text: str, submit_enter: bool = True) -> None:
        if text:
            self.send_message({"type": "inject_text", "text": text, "submitEnter": submit_enter})

    def send_stream_config(self, preset: str = "auto", mode: str = "desktop", fps: int = 30, quality: int = 70) -> None:
        self.send_message({"type": "stream_config", "preset": preset, "mode": mode, "fps": fps, "quality": quality})

    def request_keyframe(self) -> None:
        self.send_message({"type": "request_keyframe"})

    def list_windows(self) -> None:
        self.send_message({"type": "list_windows"})

    def focus_window(self, hwnd: int | None = None, title_query: str | None = None) -> None:
        msg: dict = {"type": "focus_window"}
        if hwnd is not None:
            msg["hwnd"] = hwnd
        if title_query:
            msg["titleQuery"] = title_query
        self.send_message(msg)

    def push_clipboard(self, text: str) -> None:
        if text:
            self.send_message({"type": "clipboard", "text": text})

    def pull_clipboard(self) -> None:
        self.send_message({"type": "get_clipboard"})

    def send_terminal_input(self, command: str) -> None:
        if command:
            self.send_message({"type": "terminal_input", "command": command})

    def set_audio_enabled(self, enabled: bool) -> None:
        self.send_message({"type": "audio_config", "enabled": bool(enabled)})

    def send_file_path(self, file_path: str, auto_clipboard: bool = True) -> None:
        if not self._active:
            return
        asyncio.run_coroutine_threadsafe(self._upload_file_async(file_path, auto_clipboard), self._loop)

    async def _upload_file_async(self, file_path: str, auto_clipboard: bool) -> None:
        import mimetypes
        if not os.path.isfile(file_path):
            self.toast_received.emit("文件不存在")
            return
        size = os.path.getsize(file_path)
        if size <= 0 or size > 24 * 1024 * 1024:
            self.toast_received.emit("文件为空或超过 24MB 限制")
            return
        name = os.path.basename(file_path)
        mime, _ = mimetypes.guess_type(name)
        mime = mime or "application/octet-stream"
        chunk_size = 48 * 1024
        with open(file_path, "rb") as f:
            raw = f.read()
        total_chunks = max(1, (len(raw) + chunk_size - 1) // chunk_size)
        tid = f"pc_{secrets.token_hex(4)}"
        self.toast_received.emit(f"正在隔空传输 {name} ...")
        for idx in range(total_chunks):
            if not self._active:
                return
            part = raw[idx * chunk_size : (idx + 1) * chunk_size]
            self._enqueue_nowait(
                {
                    "type": "file_transfer_chunk",
                    "transferId": tid,
                    "fileName": name,
                    "mimeType": mime,
                    "totalSize": len(raw),
                    "chunkIndex": idx,
                    "totalChunks": total_chunks,
                    "dataBase64": base64.b64encode(part).decode("ascii"),
                    "autoClipboard": auto_clipboard,
                }
            )
            if total_chunks > 1:
                await asyncio.sleep(0.012)

    # ------------------------------------------------------------------
    # Async Session Lifecycle
    # ------------------------------------------------------------------
    async def _stop_session(self, emit_idle: bool) -> None:
        self._active = False
        self._send_queue = None
        if self._session_task is not None:
            self._session_task.cancel()
            try:
                await self._session_task
            except BaseException:
                pass
            self._session_task = None
        if emit_idle:
            self.state_changed.emit("idle", "已断开连接")

    async def _start_connect(self, target: dict) -> None:
        await self._stop_session(emit_idle=False)
        self._session_task = asyncio.create_task(self._connect_and_run(target))

    async def _connect_and_run(self, target: dict) -> None:
        device_code = normalize_device_id(str(target.get("deviceCode", "")))
        direct_host = str(target.get("host", "")).strip()
        port = int(target.get("port") or 9480)
        pin = str(target.get("pin") or "")
        token = str(target.get("trustedDeviceToken") or "")
        preset = str(target.get("preset") or "auto")
        force_route = str(target.get("forceRoute") or "")  # "", "lan", "tunnel", "relay"
        pc_name = f"PC-{socket.gethostname()}"

        merged = dict(target)
        merged["deviceCode"] = device_code
        merged["port"] = port

        candidates: list[tuple[str, str, float]] = []

        if len(device_code) == 9:
            self.state_changed.emit("connecting", f"正在寻址识别码 {device_code[:3]} {device_code[3:6]} {device_code[6:]}...")
            rec = await resolve_device_directory(device_code, timeout=4.2)
            if rec:
                merged["hostName"] = rec.get("hostName") or merged.get("hostName") or "Windows 主机"
                merged["host"] = rec.get("lanIp") or direct_host
                merged["port"] = int(rec.get("lanPort") or port)
                if rec.get("tailscaleIp"):
                    merged["tailscaleHost"] = rec["tailscaleIp"]
                if rec.get("publicWssUrl"):
                    merged["publicWssUrl"] = rec["publicWssUrl"]
                if rec.get("hevcDirectUrl"):
                    merged["hevcDirectUrl"] = rec["hevcDirectUrl"]
                if rec.get("hevcTailscaleUrl"):
                    merged["hevcTailscaleUrl"] = rec["hevcTailscaleUrl"]

            lan_ip = str(merged.get("host") or "").strip()
            lan_port = int(merged.get("port") or 9480)
            ts_ip = str(merged.get("tailscaleHost") or "").strip()
            pub_wss = str(merged.get("publicWssUrl") or "").strip()

            if force_route not in ("relay", "p2p"):
                if force_route != "tunnel":
                    if lan_ip:
                        candidates.append((f"ws://{lan_ip}:{lan_port}/ws", "局域网", 0.95))
                    if ts_ip:
                        candidates.append((f"ws://{ts_ip}:{lan_port}/ws", "Tailscale", 1.2))
                if pub_wss and force_route == "tunnel":
                    candidates.append((pub_wss, "云隧道", 4.5))
        else:
            if not direct_host:
                self.state_changed.emit("failed", "请输入 9 位本机识别码或有效的 IP 地址")
                return
            if direct_host.startswith("ws://") or direct_host.startswith("wss://"):
                candidates.append((direct_host, "直连", 4.5))
            else:
                candidates.append((f"ws://{direct_host}:{port}/ws", "直连", 3.5))

        for url, label, timeout in candidates:
            self.state_changed.emit("connecting", f"正在通过{label}通道连接...")
            res = await self._try_direct_ws(url, label, merged, pc_name, pin, token, preset, timeout)
            if res == "ran":
                return
            if res == "auth_failed":
                return

        # Cross-LAN primary path: Domestic UDP P2P hole-punching (MUST run BEFORE overseas Cloudflare tunnel!)
        if len(device_code) == 9 and force_route not in ("lan", "tunnel", "relay") and UDPP2PEndpoint is not None:
            self.state_changed.emit("connecting", "正在进行国内 UDP P2P 打洞直连...")
            p2p_res = await self._try_udp_p2p(device_code, merged, pc_name, pin, token, preset)
            if p2p_res in ("ran", "auth_failed"):
                return
            if force_route == "p2p":
                self.state_changed.emit("failed", "UDP P2P 打洞未成功（双侧可能均为严格对称 NAT）")
                return

        # Fallback to Cloudflare WSS Tunnel only if UDP P2P couldn't punch
        pub_wss_fallback = str(merged.get("publicWssUrl") or "").strip()
        if len(device_code) == 9 and pub_wss_fallback and force_route not in ("lan", "p2p", "relay", "tunnel"):
            self.state_changed.emit("connecting", "P2P 受限，切换高速云隧道...")
            res = await self._try_direct_ws(pub_wss_fallback, "云隧道", merged, pc_name, pin, token, preset, 4.0)
            if res in ("ran", "auth_failed"):
                return

        if len(device_code) == 9 and force_route not in ("lan", "tunnel"):
            self.state_changed.emit("connecting", "P2P 未直通，自动回退跨网中继通道...")
            await self._run_mqtt_relay(device_code, merged, pc_name, pin, token, preset)
            return

        self.state_changed.emit("failed", "无法连接到目标电脑，请确认对方已启动 LapDuo 被控端")

    async def _try_direct_ws(
        self,
        url: str,
        label: str,
        merged: dict,
        pc_name: str,
        pin: str,
        token: str,
        preset: str,
        timeout: float,
    ) -> str:
        writer: asyncio.StreamWriter | None = None
        try:
            reader, writer = await _open_ws_client(url, timeout=timeout)
        except Exception:
            return "unreachable"

        auth_msg = {
            "type": "auth",
            "pin": pin,
            "deviceToken": token or None,
            "issueTrustToken": True,
            "deviceName": pc_name,
            "capabilities": ["ldf2_tiles", "frame_ack"],
            "fps": 32 if label == "局域网" else 24,
            "quality": 72 if label == "局域网" else 60,
            "mode": "desktop",
        }
        try:
            writer.write(_ws_client_frame(0x1, json.dumps(auth_msg, ensure_ascii=False).encode("utf-8")))
            await writer.drain()
            op, payload = await asyncio.wait_for(_ws_read_frame(reader), timeout=timeout)
            if op != 0x1:
                writer.close()
                return "unreachable"
            first = json.loads(payload.decode("utf-8"))
            if first.get("type") != "auth_result":
                writer.close()
                return "unreachable"
            if not first.get("ok"):
                writer.close()
                self.state_changed.emit("failed", str(first.get("message") or "访问密码错误"))
                return "auth_failed"
        except Exception:
            try:
                writer.close()
            except Exception:
                pass
            return "unreachable"

        self._route_label = f"{label}·LDF2"
        self._active = True
        self._send_queue = asyncio.Queue(maxsize=256)
        self._reset_stats()

        auth_info = dict(merged)
        auth_info.update(first)
        auth_info["routeLabel"] = self._route_label
        self.auth_succeeded.emit(auth_info)
        self.state_changed.emit("connected", f"已连接 {auth_info.get('hostName', 'Windows 主机')} ({self._route_label})")

        if preset != "auto":
            self._enqueue_nowait({"type": "stream_config", "preset": preset, "mode": "desktop", "fps": 30, "quality": 70})
        self._enqueue_nowait({"type": "list_windows"})

        async def writer_loop() -> None:
            assert self._send_queue is not None
            while self._active:
                msg = await self._send_queue.get()
                raw = json.dumps(msg, ensure_ascii=False).encode("utf-8")
                writer.write(_ws_client_frame(0x1, raw))
                await writer.drain()

        async def ping_loop() -> None:
            while self._active:
                await asyncio.sleep(2.2)
                self._enqueue_nowait({"type": "ping", "clientTs": int(time.time() * 1000)})

        wt = asyncio.create_task(writer_loop())
        pt = asyncio.create_task(ping_loop())
        try:
            while self._active:
                op, data = await _ws_read_frame(reader)
                if op == 0x8:
                    break
                if op == 0x9:
                    writer.write(_ws_client_frame(0xA, data))
                    await writer.drain()
                    continue
                if op == 0x2:
                    self._handle_binary_frame(data)
                elif op == 0x1:
                    self._handle_json_text(data.decode("utf-8", errors="replace"))
        except asyncio.CancelledError:
            raise
        except Exception as exc:
            if self._active:
                self.state_changed.emit("failed", f"连接已断开: {exc}")
        finally:
            self._active = False
            wt.cancel()
            pt.cancel()
            try:
                writer.close()
            except Exception:
                pass
        return "ran"

    async def _exchange_p2p_signaling(
        self,
        device_code: str,
        session_id: str,
        pub_key_b64: str,
        candidates: list[dict],
        timeout: float = 4.5,
    ) -> dict | None:
        send_topic = c2h_topic(device_code, session_id)
        recv_topic = h2c_topic(device_code, session_id)
        offer = {
            "type": "p2p_offer",
            "sessionId": session_id,
            "pubKey": pub_key_b64,
            "candidates": candidates,
        }
        offer_bytes = json.dumps(offer, separators=(",", ":")).encode("utf-8")

        for host, port, path in BROKERS:
            writer: asyncio.StreamWriter | None = None
            try:
                reader, writer = await _open_ws_client(f"wss://{host}:{port}{path}", subprotocol="mqtt", timeout=3.5)
                writer.write(_ws_client_frame(0x2, _mqtt_connect(f"ld_sig_{session_id}", keepalive=20)))
                await writer.drain()
                deadline = time.monotonic() + timeout
                sent_offer = False
                while time.monotonic() < deadline:
                    rem = max(0.15, deadline - time.monotonic())
                    op, raw = await asyncio.wait_for(_ws_read_frame(reader), timeout=rem)
                    if op == 0x8:
                        break
                    if op != 0x2:
                        continue
                    for ptype, topic, payload in _mqtt_decode(raw):
                        if ptype == 2:
                            writer.write(_ws_client_frame(0x2, _mqtt_subscribe(1, recv_topic)))
                            await writer.drain()
                        elif ptype == 9 and not sent_offer:
                            sent_offer = True
                            writer.write(_ws_client_frame(0x2, _mqtt_publish(send_topic, offer_bytes)))
                            await writer.drain()
                        elif ptype == 3 and topic == recv_topic:
                            obj = json.loads(payload.decode("utf-8", errors="replace"))
                            if obj.get("type") == "p2p_answer":
                                return obj
            except Exception:
                pass
            finally:
                if writer is not None:
                    try:
                        writer.close()
                    except Exception:
                        pass
        return None

    async def _try_udp_p2p(
        self,
        device_code: str,
        merged: dict,
        pc_name: str,
        pin: str,
        token: str,
        preset: str,
    ) -> str:
        assert UDPP2PEndpoint is not None
        session_id = f"p2p_{secrets.token_hex(4)}"
        loop = asyncio.get_running_loop()
        auth_future: asyncio.Future[dict] = loop.create_future()
        done_event = asyncio.Event()
        disconnect_reason = ""

        def on_json(obj: dict) -> None:
            if obj.get("type") == "auth_result" and not auth_future.done():
                auth_future.set_result(obj)
            else:
                self._handle_json_obj(obj)

        def on_disc(reason: str) -> None:
            nonlocal disconnect_reason
            disconnect_reason = reason
            done_event.set()

        ep = UDPP2PEndpoint(
            is_host=False,
            session_id=session_id,
            on_binary_frame=self._handle_binary_frame,
            on_json_message=on_json,
            on_disconnect=on_disc,
        )
        try:
            await ep.open(0)
            my_candidates = await ep.discover_stun_candidates(timeout=2.0)
            if not my_candidates:
                await ep.close()
                return "unreachable"

            answer = await self._exchange_p2p_signaling(device_code, session_id, ep.public_key_b64, my_candidates, timeout=7.0)
            if not answer or not answer.get("ok"):
                await ep.close()
                return "unreachable"

            peer_pub = str(answer.get("pubKey") or "")
            peer_cands = list(answer.get("candidates") or [])
            if not peer_pub or not peer_cands:
                await ep.close()
                return "unreachable"

            ep.set_peer_public_key(peer_pub)
            punched = await ep.punch(peer_cands, timeout=4.2)
            if not punched:
                await ep.close()
                return "unreachable"

            # Direct UDP tunnel established! Send auth over encrypted reliable UDP channel
            ep.send_json(
                {
                    "type": "auth",
                    "pin": pin,
                    "deviceToken": token or None,
                    "issueTrustToken": True,
                    "deviceName": pc_name,
                    "capabilities": ["ldf2_tiles", "frame_ack"],
                    "fps": 30,
                    "quality": 70,
                    "mode": "desktop",
                }
            )
            try:
                first = await asyncio.wait_for(auth_future, timeout=4.0)
            except asyncio.TimeoutError:
                await ep.close()
                return "unreachable"

            if not first.get("ok"):
                await ep.close()
                self.state_changed.emit("failed", str(first.get("message") or "访问密码错误"))
                return "auth_failed"

            self._route_label = "P2P直连·UDP"
            self._active = True
            self._send_queue = asyncio.Queue(maxsize=256)
            self._reset_stats()

            auth_info = dict(merged)
            auth_info.update(first)
            auth_info["routeLabel"] = self._route_label
            self.auth_succeeded.emit(auth_info)
            self.state_changed.emit("connected", f"已通过国内 UDP P2P 直连 {auth_info.get('hostName', 'Windows 主机')}")

            if preset != "auto":
                self._enqueue_nowait({"type": "stream_config", "preset": preset, "mode": "desktop", "fps": 30, "quality": 70})
            self._enqueue_nowait({"type": "list_windows"})

            async def writer_loop() -> None:
                assert self._send_queue is not None
                while self._active and not ep.closed:
                    msg = await self._send_queue.get()
                    ep.send_json(msg)

            async def ping_loop() -> None:
                while self._active and not ep.closed:
                    await asyncio.sleep(2.0)
                    self._enqueue_nowait({"type": "ping", "clientTs": int(time.time() * 1000)})

            wt = asyncio.create_task(writer_loop())
            pt = asyncio.create_task(ping_loop())
            try:
                await done_event.wait()
                if self._active and disconnect_reason:
                    self.state_changed.emit("failed", disconnect_reason)
            except asyncio.CancelledError:
                raise
            finally:
                self._active = False
                wt.cancel()
                pt.cancel()
                await ep.close()
            return "ran"
        except asyncio.CancelledError:
            await ep.close()
            raise
        except Exception:
            await ep.close()
            return "unreachable"

    async def _run_mqtt_relay(
        self,
        device_code: str,
        merged: dict,
        pc_name: str,
        pin: str,
        token: str,
        preset: str,
    ) -> None:
        session_id = secrets.token_hex(4)
        send_topic = c2h_topic(device_code, session_id)
        recv_topic = h2c_topic(device_code, session_id)

        reader: asyncio.StreamReader | None = None
        writer: asyncio.StreamWriter | None = None
        for host, port, path in BROKERS:
            try:
                r, w = await _open_ws_client(f"wss://{host}:{port}{path}", subprotocol="mqtt", timeout=6.0)
                w.write(_ws_client_frame(0x2, _mqtt_connect(f"ld_pc_{session_id}", keepalive=30)))
                await w.drain()
                _, ack = await asyncio.wait_for(_ws_read_frame(r), timeout=5.0)
                if any(p[0] == 2 for p in _mqtt_decode(ack)):
                    w.write(_ws_client_frame(0x2, _mqtt_subscribe(2, recv_topic)))
                    await w.drain()
                    reader, writer = r, w
                    break
                w.close()
            except Exception:
                pass

        if reader is None or writer is None:
            self.state_changed.emit("failed", "无法连接跨网中继服务器，请检查本机网络")
            return

        self._route_label = "跨网中继·LDF2"
        self._active = True
        self._send_queue = asyncio.Queue(maxsize=256)
        self._reset_stats()

        auth_msg = {
            "type": "auth",
            "pin": pin,
            "deviceToken": token or None,
            "issueTrustToken": True,
            "deviceName": pc_name,
            "capabilities": ["ldf2_tiles", "frame_ack"],
            "fps": 18,
            "quality": 52,
            "mode": "desktop",
        }
        writer.write(_ws_client_frame(0x2, _mqtt_publish(send_topic, json.dumps(auth_msg).encode("utf-8"))))
        await writer.drain()

        write_lock = asyncio.Lock()
        authed = False

        async def writer_loop() -> None:
            assert self._send_queue is not None
            while self._active:
                msg = await self._send_queue.get()
                raw = json.dumps(msg, ensure_ascii=False).encode("utf-8")
                async with write_lock:
                    writer.write(_ws_client_frame(0x2, _mqtt_publish(send_topic, raw)))
                    await writer.drain()

        async def keepalive_loop() -> None:
            while self._active:
                await asyncio.sleep(2.5)
                if authed:
                    self._enqueue_nowait({"type": "ping", "clientTs": int(time.time() * 1000)})
                async with write_lock:
                    writer.write(_ws_client_frame(0x2, b"\xC0\x00"))
                    await writer.drain()

        wt = asyncio.create_task(writer_loop())
        kt = asyncio.create_task(keepalive_loop())
        auth_deadline = time.monotonic() + 7.0
        try:
            while self._active:
                read_timeout = max(0.5, auth_deadline - time.monotonic()) if not authed else 30.0
                op, data = await asyncio.wait_for(_ws_read_frame(reader), timeout=read_timeout)
                if op == 0x8:
                    break
                if op != 0x2:
                    continue
                for ptype, topic, payload in _mqtt_decode(data):
                    if ptype != 3 or topic != recv_topic:
                        continue
                    if (
                        (len(payload) >= 24 and payload[:4] == LDF2_MAGIC)
                        or (len(payload) > 20 and payload[:4] == LDF1_MAGIC)
                        or (len(payload) > 16 and payload[:4] == b"LDA1")
                    ):
                        self._handle_binary_frame(payload)
                    else:
                        txt = payload.decode("utf-8", errors="replace")
                        try:
                            obj = json.loads(txt)
                        except Exception:
                            continue
                        if obj.get("type") == "auth_result":
                            if obj.get("ok"):
                                authed = True
                                info = dict(merged)
                                info.update(obj)
                                info["routeLabel"] = self._route_label
                                self.auth_succeeded.emit(info)
                                self.state_changed.emit("connected", f"已连接 {info.get('hostName', 'Windows 主机')} ({self._route_label})")
                                if preset != "auto":
                                    self._enqueue_nowait({"type": "stream_config", "preset": preset, "mode": "desktop", "fps": 18, "quality": 52})
                                self._enqueue_nowait({"type": "list_windows"})
                            else:
                                self.state_changed.emit("failed", str(obj.get("message") or "访问密码错误"))
                                return
                        else:
                            self._handle_json_obj(obj)
        except asyncio.TimeoutError:
            if not authed:
                self.state_changed.emit("failed", f"未检测到识别码 {device_code[:3]} {device_code[3:6]} {device_code[6:]} 在线")
        except asyncio.CancelledError:
            raise
        except Exception as exc:
            if self._active:
                self.state_changed.emit("failed", f"中继连接中断: {exc}")
        finally:
            self._active = False
            wt.cancel()
            kt.cancel()
            try:
                writer.close()
            except Exception:
                pass

    # ------------------------------------------------------------------
    # Binary & JSON Protocol Dispatch
    # ------------------------------------------------------------------
    def _reset_stats(self) -> None:
        self._fps_count = 0
        self._bytes_window = 0
        self._last_stat_ts = time.monotonic()
        self._last_rtt_ms = 0

    def _record_stat(self, byte_count: int, count_frame: bool) -> None:
        self._bytes_window += byte_count
        if count_frame:
            self._fps_count += 1
        now = time.monotonic()
        elapsed = now - self._last_stat_ts
        if elapsed >= 1.0:
            fps = int(round(self._fps_count / elapsed))
            kbps = (self._bytes_window / 1024.0) / elapsed
            self._fps_count = 0
            self._bytes_window = 0
            self._last_stat_ts = now
            self.stats_updated.emit(fps, self._last_rtt_ms, kbps, self._route_label)

    def _handle_binary_frame(self, data: bytes) -> None:
        if len(data) > 16 and data[:4] == b"LDA1":
            self.audio_frame.emit(data)
            return

        if len(data) >= 24 and data[:4] == LDF2_MAGIC:
            _, sw, sh, fw, fh, cx_u16, cy_u16, seq, flags, tile_count = struct.unpack(">4sHHHHHHIHH", data[:24])
            if seq > 0 and tile_count > 0:
                self._enqueue_nowait({"type": "frame_ack", "seq": seq})
            is_keyframe = (flags & 2) != 0
            cursor = 24
            patches: list[tuple[int, int, int, int, QImage]] = []
            for _ in range(tile_count):
                if cursor + 12 > len(data):
                    break
                tx, ty, tw, th, dlen = struct.unpack(">HHHHI", data[cursor : cursor + 12])
                cursor += 12
                if cursor + dlen > len(data):
                    break
                img = QImage.fromData(data[cursor : cursor + dlen], "JPEG")
                cursor += dlen
                if not img.isNull():
                    patches.append((tx, ty, tw, th, img))
            self._record_stat(len(data), count_frame=bool(patches))
            self.ldf2_frame.emit(sw, sh, fw, fh, cx_u16 / 65535.0, cy_u16 / 65535.0, is_keyframe, patches)
            return

        if len(data) > 20 and data[:4] == LDF1_MAGIC:
            _, sw, sh, cx_u16, cy_u16, seq, _flags = struct.unpack(">4sHHHHII", data[:20])
            if seq > 0:
                self._enqueue_nowait({"type": "frame_ack", "seq": seq})
            img = QImage.fromData(data[20:], "JPEG")
            if not img.isNull():
                self._record_stat(len(data), count_frame=True)
                self.ldf1_frame.emit(sw, sh, cx_u16 / 65535.0, cy_u16 / 65535.0, img)

    def _handle_json_text(self, text: str) -> None:
        try:
            obj = json.loads(text)
        except Exception:
            return
        self._handle_json_obj(obj)

    def _handle_json_obj(self, obj: dict) -> None:
        mtype = obj.get("type", "")
        if mtype == "window_list":
            self.windows_updated.emit(list(obj.get("windows") or []))
        elif mtype == "terminal_output":
            chunk = str(obj.get("chunk") or "")
            if chunk:
                self.terminal_output.emit(chunk)
        elif mtype == "clipboard":
            txt = str(obj.get("text") or "")
            if txt:
                self.clipboard_received.emit(txt)
        elif mtype == "toast":
            msg = str(obj.get("message") or "")
            if msg:
                self.toast_received.emit(msg)
        elif mtype == "pong":
            ts = obj.get("clientTs")
            if ts:
                self._last_rtt_ms = max(1, int(time.time() * 1000) - int(ts))

#!/usr/bin/env python3
"""
Cross-network directory & WSS MQTT 3.1.1 session bridge for LapDuo Host.
Matches `Packages/LapDuoCore/Sources/LapDuoCore/Relay/AnywhereRelayCodec.swift` byte-for-byte:
- Publishes an encrypted endpoint record keyed by the 9-digit `device_id` so the user's iPhone Duo
  can resolve LAN IP / Tailscale IP / optional Cloudflare Tunnel URL without manual IP entry.
- Bridges session messages over MQTT-over-WSS (`wss://broker.emqx.io:8084/mqtt`) when direct routes
  are blocked by carrier NAT.
"""

from __future__ import annotations

import asyncio
import base64
import hashlib
import hmac
import json
import os
import re
import secrets
import shutil
import ssl
import struct
import time
from typing import Callable, Awaitable

BROKERS: list[tuple[str, int, str]] = [
    ("broker.emqx.io", 8084, "/mqtt"),
    ("test.mosquitto.org", 8081, "/mqtt"),
]


def normalize_device_id(raw: str) -> str:
    return "".join(ch for ch in raw if ch.isdigit())


def topic_token(device_id: str) -> str:
    clean = normalize_device_id(device_id)
    return hashlib.sha256(f"lapduo-anywhere-topic-v2:{clean}".encode("utf-8")).hexdigest()[:24]


def directory_topic(device_id: str) -> str:
    return f"lapduo/v2/dir/{topic_token(device_id)}"


def c2h_wildcard_topic(device_id: str) -> str:
    return f"lapduo/v2/c2h/{topic_token(device_id)}/+"


def h2c_topic(device_id: str, session_id: str) -> str:
    return f"lapduo/v2/h2c/{topic_token(device_id)}/{session_id}"


def wechat_notify_topic(device_id: str) -> str:
    return f"lapduo/v2/wxnotify/{topic_token(device_id)}"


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


def seal_directory_record(record: dict, device_id: str) -> bytes:
    clean = normalize_device_id(device_id)
    plain = json.dumps(record, separators=(",", ":"), ensure_ascii=False).encode("utf-8")
    enc_key = hashlib.sha256(f"lapduo-dir-enc-v2:{clean}".encode("utf-8")).digest()
    mac_key = hashlib.sha256(f"lapduo-dir-mac-v2:{clean}".encode("utf-8")).digest()
    iv = secrets.token_bytes(12)
    cipher = _xor_keystream(plain, enc_key, iv)
    tag = hmac.new(mac_key, iv + cipher, hashlib.sha256).digest()[:16]
    return iv + cipher + tag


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
# Minimal MQTT 3.1.1 over Client-Masked WebSocket Helpers
# ---------------------------------------------------------------------------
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


def mqtt_encode_connect(client_id: str, keepalive: int = 35) -> bytes:
    cid = client_id.encode("utf-8")
    vh = b"\x00\x04MQTT\x04\x02" + struct.pack(">H", keepalive) + struct.pack(">H", len(cid)) + cid
    return b"\x10" + _mqtt_varlen(len(vh)) + vh


def mqtt_encode_subscribe(packet_id: int, topic: str) -> bytes:
    tb = topic.encode("utf-8")
    body = struct.pack(">H", packet_id) + struct.pack(">H", len(tb)) + tb + b"\x00"
    return b"\x82" + _mqtt_varlen(len(body)) + body


def mqtt_encode_publish(topic: str, payload: bytes, retain: bool = False) -> bytes:
    tb = topic.encode("utf-8")
    body = struct.pack(">H", len(tb)) + tb + payload
    first = b"\x31" if retain else b"\x30"
    return first + _mqtt_varlen(len(body)) + body


def mqtt_decode_packets(buf: bytes) -> list[tuple[int, str, bytes]]:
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


async def _ws_read_server_frame(reader: asyncio.StreamReader) -> tuple[int, bytes]:
    hdr = await reader.readexactly(2)
    opcode = hdr[0] & 0x0F
    masked = (hdr[1] & 0x80) != 0
    length = hdr[1] & 0x7F
    if length == 126:
        length = struct.unpack(">H", await reader.readexactly(2))[0]
    elif length == 127:
        length = struct.unpack(">Q", await reader.readexactly(8))[0]
    mask_key = await reader.readexactly(4) if masked else b""
    data = bytearray(await reader.readexactly(length))
    if masked:
        for i in range(length):
            data[i] ^= mask_key[i & 3]
    return opcode, bytes(data)


# ---------------------------------------------------------------------------
# Optional `cloudflared` Quick Tunnel Helper
# ---------------------------------------------------------------------------
def find_cloudflared_binary() -> str | None:
    candidates = [
        shutil.which("cloudflared"),
        r"D:\cloudflared.exe",
        str(os.path.join(os.path.dirname(__file__), "bin", "cloudflared.exe")),
    ]
    for c in candidates:
        if c and os.path.isfile(c):
            return c
    return None


async def start_cloudflared_quick_tunnel(local_port: int, on_url: Callable[[str], None]) -> asyncio.subprocess.Process | None:
    exe = find_cloudflared_binary()
    if not exe:
        return None
    try:
        proc = await asyncio.create_subprocess_exec(
            exe,
            "tunnel",
            "--url",
            f"http://127.0.0.1:{local_port}",
            "--no-autoupdate",
            stdout=asyncio.subprocess.PIPE,
            stderr=asyncio.subprocess.STDOUT,
        )
    except Exception:
        return None

    url_re = re.compile(r"https://([a-z0-9-]+\.trycloudflare\.com)")

    async def watch_output() -> None:
        assert proc.stdout is not None
        while True:
            line = await proc.stdout.readline()
            if not line:
                break
            text = line.decode("utf-8", errors="replace")
            m = url_re.search(text)
            if m:
                on_url(f"wss://{m.group(1)}/ws")

    asyncio.create_task(watch_output())
    return proc


# ---------------------------------------------------------------------------
# Persistent Host Anywhere Bridge
# ---------------------------------------------------------------------------
class HostAnywhereBridge:
    def __init__(
        self,
        device_id: str,
        build_record_fn: Callable[[], dict],
        on_relay_message: Callable[[str, dict, Callable[[bytes], Awaitable[None]]], Awaitable[None]],
    ) -> None:
        self.device_id = normalize_device_id(device_id)
        self.build_record_fn = build_record_fn
        self.on_relay_message = on_relay_message
        self.online_broker: str | None = None
        self._writer: asyncio.StreamWriter | None = None
        self._write_lock = asyncio.Lock()

    async def run_forever(self) -> None:
        broker_idx = 0
        while True:
            host, port, path = BROKERS[broker_idx % len(BROKERS)]
            try:
                await self._run_single_broker(host, port, path)
            except asyncio.CancelledError:
                raise
            except Exception:
                self.online_broker = None
                broker_idx += 1
                await asyncio.sleep(3.0)

    async def publish_directory_now(self) -> None:
        if not self._writer:
            return
        rec = self.build_record_fn()
        sealed = seal_directory_record(rec, self.device_id)
        pkt = mqtt_encode_publish(directory_topic(self.device_id), sealed, retain=False)
        async with self._write_lock:
            if self._writer:
                self._writer.write(_ws_client_frame(0x2, pkt))
                await self._writer.drain()

    async def publish_wechat_notification(self, event_dict: dict) -> None:
        """Publishes an end-to-end encrypted WeChat-only notification for Home-Hub / background iOS listeners."""
        if not self._writer:
            return
        payload_obj = {
            "id": str(event_dict.get("notificationId") or event_dict.get("id") or ""),
            "sender": str(event_dict.get("sender") or "微信联系人"),
            "preview": str(event_dict.get("preview") or "收到新微信消息"),
            "timestamp": int(event_dict.get("timestamp") or int(time.time())),
            "source": str(event_dict.get("source") or "wechat"),
            "thumbnailBase64": event_dict.get("thumbnailBase64"),
        }
        sealed = seal_directory_record(payload_obj, self.device_id)
        pkt = mqtt_encode_publish(wechat_notify_topic(self.device_id), sealed, retain=False)
        async with self._write_lock:
            if self._writer:
                self._writer.write(_ws_client_frame(0x2, pkt))
                await self._writer.drain()

    async def _run_single_broker(self, host: str, port: int, path: str) -> None:
        ctx = ssl.create_default_context()
        reader, writer = await asyncio.wait_for(
            asyncio.open_connection(host, port, ssl=ctx, server_hostname=host),
            timeout=8.0,
        )
        key = base64.b64encode(secrets.token_bytes(16)).decode("ascii")
        upgrade = (
            f"GET {path} HTTP/1.1\r\n"
            f"Host: {host}:{port}\r\n"
            "Upgrade: websocket\r\n"
            "Connection: Upgrade\r\n"
            f"Sec-WebSocket-Key: {key}\r\n"
            "Sec-WebSocket-Version: 13\r\n"
            "Sec-WebSocket-Protocol: mqtt\r\n\r\n"
        ).encode("ascii")
        writer.write(upgrade)
        await writer.drain()
        resp = await asyncio.wait_for(reader.readuntil(b"\r\n\r\n"), timeout=6.0)
        if b"101" not in resp.splitlines()[0]:
            writer.close()
            raise RuntimeError("WSS upgrade rejected")

        cid = f"ld_host_{secrets.token_hex(5)}"
        writer.write(_ws_client_frame(0x2, mqtt_encode_connect(cid, keepalive=30)))
        await writer.drain()
        _, raw_ack = await asyncio.wait_for(_ws_read_server_frame(reader), timeout=6.0)
        pkts = mqtt_decode_packets(raw_ack)
        if not any(p[0] == 2 for p in pkts):
            writer.close()
            raise RuntimeError("MQTT CONNACK failed")

        self._writer = writer
        self.online_broker = f"{host}:{port}"

        # Subscribe to incoming client relay packets (`lapduo/v2/c2h/<token>/+`)
        sub_pkt = mqtt_encode_subscribe(1, c2h_wildcard_topic(self.device_id))
        async with self._write_lock:
            writer.write(_ws_client_frame(0x2, sub_pkt))
            await writer.drain()

        await self.publish_directory_now()

        async def heartbeat_loop() -> None:
            while True:
                await asyncio.sleep(22.0)
                async with self._write_lock:
                    writer.write(_ws_client_frame(0x2, b"\xC0\x00"))
                    await writer.drain()
                await self.publish_directory_now()

        hb_task = asyncio.create_task(heartbeat_loop())
        try:
            while True:
                opcode, frame_data = await _ws_read_server_frame(reader)
                if opcode == 0x8:
                    break
                if opcode == 0x9:
                    async with self._write_lock:
                        writer.write(_ws_client_frame(0xA, frame_data))
                        await writer.drain()
                    continue
                if opcode != 0x2:
                    continue

                for ptype, topic, payload in mqtt_decode_packets(frame_data):
                    if ptype != 3:
                        continue
                    parts = topic.split("/")
                    if len(parts) == 5 and parts[2] == "c2h":
                        session_id = parts[4]
                        reply_topic = h2c_topic(self.device_id, session_id)

                        async def send_reply(blob: bytes, rtopic: str = reply_topic) -> None:
                            pub = mqtt_encode_publish(rtopic, blob, retain=False)
                            async with self._write_lock:
                                writer.write(_ws_client_frame(0x2, pub))
                                await writer.drain()

                        try:
                            msg_obj = json.loads(payload.decode("utf-8"))
                            await self.on_relay_message(session_id, msg_obj, send_reply)
                        except Exception:
                            pass
        finally:
            hb_task.cancel()
            self._writer = None
            self.online_broker = None
            try:
                writer.close()
            except Exception:
                pass

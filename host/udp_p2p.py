#!/usr/bin/env python3
"""
LapDuo Native Domestic UDP P2P Hole-Punching & Encrypted Transport (`udp_p2p.py`)
=================================================================================
Shared wire-protocol implementation used by both the Windows Host (`lapduo_host.py`)
and the Windows Standalone Desktop Client (`desktop/client_transport.py`), matching
`Packages/LapDuoCore/Sources/LapDuoCore/P2P/UDPP2PCodec.swift` byte-for-byte.

Architecture:
  - Signaling: piggybacks on the existing encrypted MQTT broker (1 small round-trip)
    to exchange STUN-discovered public `IP:Port`, LAN candidates, and X25519 public keys.
  - Crypto: X25519 ECDH -> HKDF-SHA256 -> ChaCha20-Poly1305 (AEAD). Every UDP packet
    carries an explicit 8-byte `(direction << 56) | counter` nonce with 12-byte
    outer header authenticated as AAD.
  - Hole punching: simultaneous symmetric UDP probe bursts + port-prediction fallback
    around symmetric NAT ports.
  - Framing over 1180-byte MTU chunks:
      * Type 0x01 PROBE      : unencrypted 12-byte header + 16-byte HMAC-SHA256 punch token
      * Type 0x02 PROBE_ACK  : unencrypted 12-byte header + 16-byte HMAC-SHA256 punch token
      * Type 0x10 CTRL_MSG   : AEAD reliable JSON control/ack/terminal (per-message seq + ACK)
      * Type 0x11 CTRL_ACK   : AEAD cumulative/selective ACK for CTRL_MSG
      * Type 0x20 FRAME_FRAG : AEAD unreliable LDF2/LDF1 video frame fragment (zero head-of-line blocking)
      * Type 0x30 KEEPALIVE  : AEAD NAT pinhole refresh (every 12s)
"""

from __future__ import annotations

import asyncio
import base64
import hashlib
import hmac
import json
import os
import secrets
import socket
import struct
import time
from typing import Awaitable, Callable

from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric.x25519 import X25519PrivateKey, X25519PublicKey
from cryptography.hazmat.primitives.ciphers.aead import ChaCha20Poly1305
from cryptography.hazmat.primitives.kdf.hkdf import HKDF

P2P_MAGIC = b"LDP2"
P2P_VERSION = 1
OUTER_HEADER_FMT = ">4sBBHI4s"  # magic(4) ver(1) ptype(1) flags(2) seq(4) session_tag(4) -> 16 bytes
OUTER_HEADER_SIZE = 16

PTYPE_PROBE = 0x01
PTYPE_PROBE_ACK = 0x02
PTYPE_CTRL_MSG = 0x10
PTYPE_CTRL_ACK = 0x11
PTYPE_FRAME_FRAG = 0x20
PTYPE_KEEPALIVE = 0x30

# Chunk payload budget: 1160 bytes keeps full UDP datagram <= 1220 bytes (safe under 4G/PPPoE 1280-1492 MTU)
FRAME_FRAG_PAYLOAD_MAX = 1140
FRAME_FRAG_HDR_FMT = ">IHH"  # frame_id(4), frag_idx(2), frag_total(2) -> 8 bytes
FRAME_FRAG_HDR_SIZE = 8

CTRL_HDR_FMT = ">I"  # ctrl_seq(4)
CTRL_HDR_SIZE = 4

STUN_MAGIC = 0x2112A442
# Domestic China STUN servers verified 18-35ms + global fallback
DOMESTIC_STUN_SERVERS: list[tuple[str, int]] = [
    ("stun.douyucdn.cn", 18000),
    ("stun.hitv.com", 3478),
    ("stun.chat.bilibili.com", 3478),
    ("stun.miwifi.com", 3478),
    ("stun.l.google.com", 19302),
]


def generate_x25519_keypair() -> tuple[X25519PrivateKey, bytes]:
    priv = X25519PrivateKey.generate()
    pub = priv.public_key().public_bytes(
        encoding=serialization.Encoding.Raw,
        format=serialization.PublicFormat.Raw,
    )
    return priv, pub


def derive_session_keys(
    my_private: X25519PrivateKey,
    peer_public_raw: bytes,
    session_id: str,
) -> tuple[bytes, bytes, bytes]:
    """Derives (aead_key_32, punch_key_32, session_tag_4) matching Swift CryptoKit HKDF-SHA256."""
    peer_pub = X25519PublicKey.from_public_bytes(peer_public_raw)
    shared = my_private.exchange(peer_pub)
    salt = f"lapduo-p2p-v1:{session_id}".encode("utf-8")
    hkdf = HKDF(
        algorithm=hashes.SHA256(),
        length=68,
        salt=salt,
        info=b"lapduo-udp-p2p-keys-v1",
    )
    material = hkdf.derive(shared)
    aead_key = material[:32]
    punch_key = material[32:64]
    session_tag = material[64:68]
    return aead_key, punch_key, session_tag


def derive_session_keys_from_raw(
    my_private_raw: bytes,
    peer_public_raw: bytes,
    session_id: str,
) -> tuple[bytes, bytes, bytes]:
    priv = X25519PrivateKey.from_private_bytes(my_private_raw)
    return derive_session_keys(priv, peer_public_raw, session_id)


def make_probe_token(punch_key: bytes, session_tag: bytes, ptype: int, seq: int) -> bytes:
    msg = session_tag + struct.pack(">BI", ptype, seq & 0xFFFFFFFF)
    return hmac.new(punch_key, msg, hashlib.sha256).digest()[:16]


def build_nonce(is_host: bool, counter: int) -> bytes:
    """12-byte ChaCha20-Poly1305 nonce: 4-byte direction tag (host=1, client=2) + 8-byte BE counter."""
    dir_tag = 1 if is_host else 2
    return struct.pack(">IQ", dir_tag, counter & 0xFFFFFFFFFFFFFFFF)


def pack_outer_header(ptype: int, flags: int, seq: int, session_tag: bytes) -> bytes:
    return struct.pack(OUTER_HEADER_FMT, P2P_MAGIC, P2P_VERSION, ptype, flags & 0xFFFF, seq & 0xFFFFFFFF, session_tag)


def unpack_outer_header(data: bytes) -> tuple[int, int, int, bytes] | None:
    if len(data) < OUTER_HEADER_SIZE:
        return None
    magic, ver, ptype, flags, seq, stag = struct.unpack(OUTER_HEADER_FMT, data[:OUTER_HEADER_SIZE])
    if magic != P2P_MAGIC or ver != P2P_VERSION:
        return None
    return ptype, flags, seq, stag


def seal_packet(
    aead: ChaCha20Poly1305,
    is_host: bool,
    ptype: int,
    flags: int,
    seq: int,
    session_tag: bytes,
    plaintext: bytes,
) -> bytes:
    hdr = pack_outer_header(ptype, flags, seq, session_tag)
    nonce = build_nonce(is_host, seq)
    ct = aead.encrypt(nonce, plaintext, hdr)
    return hdr + ct


def open_packet(
    aead: ChaCha20Poly1305,
    peer_is_host: bool,
    data: bytes,
) -> tuple[int, int, int, bytes, bytes] | None:
    parsed = unpack_outer_header(data)
    if parsed is None:
        return None
    ptype, flags, seq, stag = parsed
    hdr = data[:OUTER_HEADER_SIZE]
    nonce = build_nonce(peer_is_host, seq)
    try:
        pt = aead.decrypt(nonce, data[OUTER_HEADER_SIZE:], hdr)
    except Exception:
        return None
    return ptype, flags, seq, stag, pt


# ---------------------------------------------------------------------------
# STUN RFC 5389 Client (shares the exact same UDP socket used for P2P!)
# ---------------------------------------------------------------------------
def build_stun_binding_request(txid: bytes) -> bytes:
    return struct.pack("!HHI", 0x0001, 0, STUN_MAGIC) + txid


def parse_stun_binding_response(data: bytes, expected_txid: bytes | None = None) -> tuple[str, int] | None:
    if len(data) < 20:
        return None
    mtype, mlen, magic = struct.unpack("!HHI", data[:8])
    if mtype != 0x0101 or magic != STUN_MAGIC:
        return None
    if expected_txid is not None and data[8:20] != expected_txid:
        return None
    pos = 20
    end = min(len(data), 20 + mlen)
    while pos + 4 <= end:
        atype, alen = struct.unpack("!HH", data[pos : pos + 4])
        val = data[pos + 4 : pos + 4 + alen]
        pos += 4 + ((alen + 3) & ~3)
        if atype == 0x0020 and len(val) >= 8 and val[1] == 0x01:  # XOR-MAPPED-ADDRESS IPv4
            xport = struct.unpack("!H", val[2:4])[0] ^ (STUN_MAGIC >> 16)
            xip = struct.unpack("!I", val[4:8])[0] ^ STUN_MAGIC
            return socket.inet_ntoa(struct.pack("!I", xip)), xport
        if atype == 0x0001 and len(val) >= 8 and val[1] == 0x01:  # MAPPED-ADDRESS IPv4
            mport = struct.unpack("!H", val[2:4])[0]
            return socket.inet_ntoa(val[4:8]), mport
    return None


def _is_stun_response(data: bytes) -> bool:
    return len(data) >= 20 and data[0] == 0x01 and data[1] == 0x01 and struct.unpack("!I", data[4:8])[0] == STUN_MAGIC


class _AsyncUDPSocketProtocol(asyncio.DatagramProtocol):
    def __init__(self, on_datagram: Callable[[bytes, tuple[str, int]], None]) -> None:
        self.on_datagram = on_datagram
        self.transport: asyncio.DatagramTransport | None = None

    def connection_made(self, transport: asyncio.BaseTransport) -> None:
        self.transport = transport  # type: ignore[assignment]

    def datagram_received(self, data: bytes, addr: tuple[str, int]) -> None:
        self.on_datagram(data, addr)

    def error_received(self, exc: Exception) -> None:
        # Ignore transient Windows ICMP Port Unreachable (WinError 10054) during hole punching
        pass


class UDPP2PEndpoint:
    """Async UDP endpoint supporting STUN discovery, NAT hole-punching, and encrypted P2P streaming."""

    def __init__(
        self,
        is_host: bool,
        session_id: str,
        on_binary_frame: Callable[[bytes], None],
        on_json_message: Callable[[dict], None],
        on_disconnect: Callable[[str], None] | None = None,
    ) -> None:
        self.is_host = is_host
        self.session_id = session_id
        self.on_binary_frame = on_binary_frame
        self.on_json_message = on_json_message
        self.on_disconnect = on_disconnect

        self._priv, self.public_key_bytes = generate_x25519_keypair()
        self.public_key_b64 = base64.b64encode(self.public_key_bytes).decode("ascii")

        self._aead: ChaCha20Poly1305 | None = None
        self._punch_key: bytes = b""
        self.session_tag: bytes = b"\x00\x00\x00\x00"

        self._transport: asyncio.DatagramTransport | None = None
        self.local_port: int = 0
        self.peer_addr: tuple[str, int] | None = None
        self.connected_event = asyncio.Event()
        self.closed = False

        # Outbound counters
        self._pkt_seq: int = 0
        self._frame_id: int = 0
        self._ctrl_tx_seq: int = 0
        self._ctrl_unacked: dict[int, tuple[bytes, float, int]] = {}  # ctrl_seq -> (wire_pkt, last_sent, retries)

        # Inbound state
        self._ctrl_rx_seen: set[int] = set()
        self._ctrl_rx_high: int = 0
        self._reassembly: dict[int, tuple[int, dict[int, bytes], float]] = {}  # fid -> (total, frags, first_ts)
        self._last_rx_ts: float = time.monotonic()

        # STUN waiter map: txid -> Future[(ip, port)]
        self._stun_waiters: dict[bytes, asyncio.Future[tuple[str, int]]] = {}
        self._bg_tasks: list[asyncio.Task] = []

    async def open(self, bind_port: int = 0) -> int:
        loop = asyncio.get_running_loop()
        sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        try:
            sock.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, 2 * 1024 * 1024)
            sock.setsockopt(socket.SOL_SOCKET, socket.SO_SNDBUF, 2 * 1024 * 1024)
        except Exception:
            pass
        # Disable Windows SIO_UDP_CONNRESET so ICMP Port Unreachable never kills recv
        if hasattr(socket, "SIO_UDP_CONNRESET"):
            try:
                sock.ioctl(socket.SIO_UDP_CONNRESET, False)  # type: ignore[attr-defined]
            except Exception:
                pass
        sock.bind(("0.0.0.0", bind_port))
        sock.setblocking(False)
        self.local_port = sock.getsockname()[1]

        transport, _ = await loop.create_datagram_endpoint(
            lambda: _AsyncUDPSocketProtocol(self._handle_datagram),
            sock=sock,
        )
        self._transport = transport
        return self.local_port

    async def discover_stun_candidates(self, timeout: float = 2.0) -> list[dict]:
        """Queries domestic STUN servers in parallel on our bound UDP socket to get public IP:Port + NAT type."""
        if not self._transport:
            return []
        loop = asyncio.get_running_loop()
        observed: list[tuple[str, int]] = []

        async def probe_one(host: str, port: int) -> tuple[str, int] | None:
            try:
                ip = await asyncio.wait_for(loop.run_in_executor(None, socket.gethostbyname, host), timeout=1.2)
            except Exception:
                return None
            txid = secrets.token_bytes(12)
            fut: asyncio.Future[tuple[str, int]] = loop.create_future()
            self._stun_waiters[txid] = fut
            req = build_stun_binding_request(txid)
            try:
                if self._transport:
                    self._transport.sendto(req, (ip, port))
                # Send one fast retry after 350ms for packet loss resilience
                try:
                    return await asyncio.wait_for(asyncio.shield(fut), timeout=0.45)
                except asyncio.TimeoutError:
                    if self._transport:
                        self._transport.sendto(req, (ip, port))
                    return await asyncio.wait_for(fut, timeout=max(0.4, timeout - 0.45))
            except Exception:
                return None
            finally:
                self._stun_waiters.pop(txid, None)

        tasks = [asyncio.create_task(probe_one(h, p)) for h, p in DOMESTIC_STUN_SERVERS[:4]]
        results = await asyncio.gather(*tasks, return_exceptions=True)
        for res in results:
            if isinstance(res, tuple):
                observed.append(res)

        candidates: list[dict] = []
        seen: set[tuple[str, int]] = set()
        for ip, port in observed:
            if (ip, port) not in seen:
                seen.add((ip, port))
                candidates.append({"ip": ip, "port": port, "kind": "srflx"})

        # Also add local LAN IP candidate (for same-LAN or router hairpinning)
        try:
            s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
            s.connect(("223.5.5.5", 80))
            lan_ip = s.getsockname()[0]
            s.close()
            if lan_ip and not lan_ip.startswith("127.") and (lan_ip, self.local_port) not in seen:
                candidates.append({"ip": lan_ip, "port": self.local_port, "kind": "host"})
        except Exception:
            pass
        return candidates

    def set_peer_public_key(self, peer_pub_b64: str) -> None:
        peer_raw = base64.b64decode(peer_pub_b64)
        aead_key, punch_key, stag = derive_session_keys(self._priv, peer_raw, self.session_id)
        self._aead = ChaCha20Poly1305(aead_key)
        self._punch_key = punch_key
        self.session_tag = stag

    def _next_seq(self) -> int:
        self._pkt_seq = (self._pkt_seq + 1) & 0xFFFFFFFF
        if self._pkt_seq == 0:
            self._pkt_seq = 1
        return self._pkt_seq

    async def punch(self, peer_candidates: list[dict], timeout: float = 4.2) -> bool:
        """Actively punches UDP NAT pinholes toward all peer candidates + nearby port predictions."""
        if not self._transport or not self._punch_key:
            return False

        targets: list[tuple[str, int]] = []
        seen: set[tuple[str, int]] = set()
        srflx_ips: list[tuple[str, int]] = []
        for c in peer_candidates:
            ip = str(c.get("ip") or "").strip()
            port = int(c.get("port") or 0)
            if ip and 1 <= port <= 65535 and (ip, port) not in seen:
                seen.add((ip, port))
                targets.append((ip, port))
                if c.get("kind") == "srflx":
                    srflx_ips.append((ip, port))

        # Symmetric NAT port-prediction spray: if peer has 2 different srflx ports (delta d),
        # or mild port-increment NAT (+1..+8), add predicted adjacent ports on the primary public IP
        if srflx_ips:
            base_ip, base_port = srflx_ips[0]
            offsets = [1, 2, 3, 4, -1, -2, 5, 6, 8, 10]
            if len(srflx_ips) >= 2 and srflx_ips[1][0] == base_ip:
                delta = srflx_ips[1][1] - base_port
                if 0 < abs(delta) <= 64:
                    offsets = [delta, delta * 2, -delta, 1, 2, -1, 3, 4]
            for off in offsets:
                p = base_port + off
                if 1024 <= p <= 65535 and (base_ip, p) not in seen:
                    seen.add((base_ip, p))
                    targets.append((base_ip, p))

        if not targets:
            return False

        deadline = time.monotonic() + timeout
        attempt = 0
        while not self.closed and not self.connected_event.is_set() and time.monotonic() < deadline:
            attempt += 1
            seq = self._next_seq()
            tok = make_probe_token(self._punch_key, self.session_tag, PTYPE_PROBE, seq)
            pkt = pack_outer_header(PTYPE_PROBE, 0, seq, self.session_tag) + tok
            # First 4 bursts target primary candidates rapidly; later bursts include port predictions
            burst = targets[:4] if attempt <= 3 else targets
            for addr in burst:
                try:
                    self._transport.sendto(pkt, addr)
                except Exception:
                    pass
            try:
                await asyncio.wait_for(self.connected_event.wait(), timeout=0.14)
                break
            except asyncio.TimeoutError:
                continue

        if self.connected_event.is_set() and not self.closed:
            self._last_rx_ts = time.monotonic()
            # Send a short confirmation burst (PROBE_ACK + KEEPALIVE) so peer never misses our ACK
            if self._transport and self.peer_addr and self._aead:
                for delay_s in (0.0, 0.08, 0.20):
                    if delay_s > 0:
                        await asyncio.sleep(delay_s)
                    if self.closed or not self._transport or not self.peer_addr:
                        break
                    a_seq = self._next_seq()
                    a_tok = make_probe_token(self._punch_key, self.session_tag, PTYPE_PROBE_ACK, a_seq)
                    a_pkt = pack_outer_header(PTYPE_PROBE_ACK, 0, a_seq, self.session_tag) + a_tok
                    ka_pkt = seal_packet(self._aead, self.is_host, PTYPE_KEEPALIVE, 0, self._next_seq(), self.session_tag, b"")
                    try:
                        self._transport.sendto(a_pkt, self.peer_addr)
                        self._transport.sendto(ka_pkt, self.peer_addr)
                    except Exception:
                        pass
            self._bg_tasks.append(asyncio.create_task(self._maintenance_loop()))
            return True
        return False

    def send_json(self, obj: dict) -> None:
        """Sends a reliable encrypted JSON control message over UDP with automatic retransmit."""
        if self.closed or not self._transport or not self._aead or not self.peer_addr:
            return
        self._ctrl_tx_seq = (self._ctrl_tx_seq + 1) & 0xFFFFFFFF
        cseq = self._ctrl_tx_seq
        raw = json.dumps(obj, separators=(",", ":"), ensure_ascii=False).encode("utf-8")
        plaintext = struct.pack(CTRL_HDR_FMT, cseq) + raw
        pkt = seal_packet(self._aead, self.is_host, PTYPE_CTRL_MSG, 0, self._next_seq(), self.session_tag, plaintext)
        self._ctrl_unacked[cseq] = (pkt, time.monotonic(), 0)
        try:
            self._transport.sendto(pkt, self.peer_addr)
        except Exception:
            pass

    def send_binary_frame(self, frame_bytes: bytes) -> None:
        """Fragments and transmits an LDF2/LDF1 video frame over unreliable encrypted UDP (zero HoL blocking)."""
        if self.closed or not self._transport or not self._aead or not self.peer_addr or not frame_bytes:
            return
        self._frame_id = (self._frame_id + 1) & 0xFFFFFFFF
        fid = self._frame_id
        total = (len(frame_bytes) + FRAME_FRAG_PAYLOAD_MAX - 1) // FRAME_FRAG_PAYLOAD_MAX
        if total > 512:
            # Guard against absurdly huge frames
            return
        for idx in range(total):
            start = idx * FRAME_FRAG_PAYLOAD_MAX
            chunk = frame_bytes[start : start + FRAME_FRAG_PAYLOAD_MAX]
            pt = struct.pack(FRAME_FRAG_HDR_FMT, fid, idx, total) + chunk
            pkt = seal_packet(self._aead, self.is_host, PTYPE_FRAME_FRAG, 0, self._next_seq(), self.session_tag, pt)
            try:
                self._transport.sendto(pkt, self.peer_addr)
            except Exception:
                break

    async def send_binary_frame_paced(self, frame_bytes: bytes) -> None:
        """Micro-paced UDP fragment sender: spreads large keyframes across 4-packet mini-bursts (~0.4ms gap)
        to prevent 5G/carrier NAT burst tail-drop while keeping tiny dirty-tile updates 0ms instant."""
        if self.closed or not self._transport or not self._aead or not self.peer_addr or not frame_bytes:
            return
        self._frame_id = (self._frame_id + 1) & 0xFFFFFFFF
        fid = self._frame_id
        total = (len(frame_bytes) + FRAME_FRAG_PAYLOAD_MAX - 1) // FRAME_FRAG_PAYLOAD_MAX
        if total > 512:
            return
        peer = self.peer_addr
        for idx in range(total):
            if self.closed or not self._transport:
                break
            start = idx * FRAME_FRAG_PAYLOAD_MAX
            chunk = frame_bytes[start : start + FRAME_FRAG_PAYLOAD_MAX]
            pt = struct.pack(FRAME_FRAG_HDR_FMT, fid, idx, total) + chunk
            pkt = seal_packet(self._aead, self.is_host, PTYPE_FRAME_FRAG, 0, self._next_seq(), self.session_tag, pt)
            try:
                self._transport.sendto(pkt, peer)
            except Exception:
                break
            # Micro-pace only for larger frames (> 8 packets / ~9 KB) to avoid overflowing 5G/router UDP burst buffers
            if total > 8 and (idx & 3) == 3 and (idx + 1) < total:
                await asyncio.sleep(0.0004)

    def _send_ctrl_ack(self, cseq: int) -> None:
        if self.closed or not self._transport or not self._aead or not self.peer_addr:
            return
        pt = struct.pack(CTRL_HDR_FMT, cseq)
        pkt = seal_packet(self._aead, self.is_host, PTYPE_CTRL_ACK, 0, self._next_seq(), self.session_tag, pt)
        try:
            self._transport.sendto(pkt, self.peer_addr)
        except Exception:
            pass

    def _handle_datagram(self, data: bytes, addr: tuple[str, int]) -> None:
        if self.closed:
            return

        # 1. STUN response?
        if _is_stun_response(data):
            txid = data[8:20]
            fut = self._stun_waiters.get(txid)
            if fut and not fut.done():
                mapped = parse_stun_binding_response(data, txid)
                if mapped:
                    fut.set_result(mapped)
            return

        parsed = unpack_outer_header(data)
        if parsed is None:
            return
        ptype, flags, seq, stag = parsed
        if stag != self.session_tag:
            return

        # 2. Hole-punch PROBE / PROBE_ACK
        if ptype in (PTYPE_PROBE, PTYPE_PROBE_ACK):
            if not self._punch_key or len(data) < OUTER_HEADER_SIZE + 16:
                return
            expected = make_probe_token(self._punch_key, self.session_tag, ptype, seq)
            if not hmac.compare_digest(data[OUTER_HEADER_SIZE : OUTER_HEADER_SIZE + 16], expected):
                return
            self._last_rx_ts = time.monotonic()
            # Prefer upgrading peer_addr on first valid probe/ack
            if self.peer_addr is None or not self.connected_event.is_set():
                self.peer_addr = addr
            if ptype == PTYPE_PROBE and self._transport:
                ack_seq = self._next_seq()
                ack_tok = make_probe_token(self._punch_key, self.session_tag, PTYPE_PROBE_ACK, ack_seq)
                ack_pkt = pack_outer_header(PTYPE_PROBE_ACK, 0, ack_seq, self.session_tag) + ack_tok
                try:
                    self._transport.sendto(ack_pkt, addr)
                except Exception:
                    pass
                # Also send a reverse probe if not yet confirmed
                if not self.connected_event.is_set():
                    p_seq = self._next_seq()
                    p_tok = make_probe_token(self._punch_key, self.session_tag, PTYPE_PROBE, p_seq)
                    p_pkt = pack_outer_header(PTYPE_PROBE, 0, p_seq, self.session_tag) + p_tok
                    try:
                        self._transport.sendto(p_pkt, addr)
                    except Exception:
                        pass
            if ptype == PTYPE_PROBE_ACK:
                was_connected = self.connected_event.is_set()
                self.peer_addr = addr
                self.connected_event.set()
                # Critical symmetric confirmation: when peer replies PROBE_ACK to our PROBE,
                # immediately send PROBE_ACK + encrypted KEEPALIVE back so peer also confirms!
                if not was_connected and self._transport:
                    ack_seq = self._next_seq()
                    ack_tok = make_probe_token(self._punch_key, self.session_tag, PTYPE_PROBE_ACK, ack_seq)
                    ack_pkt = pack_outer_header(PTYPE_PROBE_ACK, 0, ack_seq, self.session_tag) + ack_tok
                    try:
                        self._transport.sendto(ack_pkt, addr)
                    except Exception:
                        pass
                    if self._aead:
                        ka = seal_packet(self._aead, self.is_host, PTYPE_KEEPALIVE, 0, self._next_seq(), self.session_tag, b"")
                        try:
                            self._transport.sendto(ka, addr)
                        except Exception:
                            pass
            return

        # 3. Encrypted data packets
        if not self._aead:
            return
        opened = open_packet(self._aead, peer_is_host=not self.is_host, data=data)
        if opened is None:
            return
        ptype, flags, seq, stag, pt = opened
        self._last_rx_ts = time.monotonic()
        # Seamless NAT rebinding support
        if addr != self.peer_addr:
            self.peer_addr = addr
        if not self.connected_event.is_set():
            self.connected_event.set()

        if ptype == PTYPE_KEEPALIVE:
            return

        if ptype == PTYPE_CTRL_ACK:
            if len(pt) >= CTRL_HDR_SIZE:
                (acked_seq,) = struct.unpack(CTRL_HDR_FMT, pt[:CTRL_HDR_SIZE])
                self._ctrl_unacked.pop(acked_seq, None)
            return

        if ptype == PTYPE_CTRL_MSG:
            if len(pt) < CTRL_HDR_SIZE:
                return
            (cseq,) = struct.unpack(CTRL_HDR_FMT, pt[:CTRL_HDR_SIZE])
            self._send_ctrl_ack(cseq)
            if cseq in self._ctrl_rx_seen or (self._ctrl_rx_high > 512 and cseq < self._ctrl_rx_high - 512):
                return
            self._ctrl_rx_seen.add(cseq)
            if cseq > self._ctrl_rx_high:
                self._ctrl_rx_high = cseq
                if len(self._ctrl_rx_seen) > 1024:
                    cutoff = self._ctrl_rx_high - 512
                    self._ctrl_rx_seen = {s for s in self._ctrl_rx_seen if s >= cutoff}
            try:
                obj = json.loads(pt[CTRL_HDR_SIZE:].decode("utf-8"))
                self.on_json_message(obj)
            except Exception:
                pass
            return

        if ptype == PTYPE_FRAME_FRAG:
            if len(pt) < FRAME_FRAG_HDR_SIZE:
                return
            fid, fidx, ftotal = struct.unpack(FRAME_FRAG_HDR_FMT, pt[:FRAME_FRAG_HDR_SIZE])
            if ftotal == 0 or fidx >= ftotal:
                return
            chunk = pt[FRAME_FRAG_HDR_SIZE:]
            if ftotal == 1:
                self.on_binary_frame(chunk)
                return
            now = time.monotonic()
            entry = self._reassembly.get(fid)
            if entry is None:
                frags = {fidx: chunk}
                self._reassembly[fid] = (ftotal, frags, now)
            else:
                _, frags, _ = entry
                frags[fidx] = chunk
            if len(frags) == ftotal:
                self._reassembly.pop(fid, None)
                full = b"".join(frags[i] for i in range(ftotal))
                # Discard older incomplete frames
                for old_fid in [k for k in self._reassembly.keys() if k < fid]:
                    self._reassembly.pop(old_fid, None)
                self.on_binary_frame(full)

    async def _maintenance_loop(self) -> None:
        """Handles reliable control retransmits, stale fragment pruning, NAT keepalives, and dead-peer detection."""
        last_ka = time.monotonic()
        try:
            while not self.closed:
                await asyncio.sleep(0.06)
                now = time.monotonic()

                # 1. Retransmit unacked reliable control packets
                if self._transport and self.peer_addr:
                    for cseq, (pkt, last_t, retries) in list(self._ctrl_unacked.items()):
                        if retries >= 10:
                            self._ctrl_unacked.pop(cseq, None)
                        elif (now - last_t) >= (0.12 * (1.4 ** min(retries, 4))):
                            try:
                                self._transport.sendto(pkt, self.peer_addr)
                            except Exception:
                                pass
                            self._ctrl_unacked[cseq] = (pkt, now, retries + 1)

                # 2. Prune incomplete video frames older than 350ms
                for fid in [k for k, v in self._reassembly.items() if (now - v[2]) > 0.35]:
                    self._reassembly.pop(fid, None)

                # 3. NAT pinhole keepalive every 10s
                if (now - last_ka) >= 10.0 and self._transport and self._aead and self.peer_addr:
                    last_ka = now
                    ka = seal_packet(self._aead, self.is_host, PTYPE_KEEPALIVE, 0, self._next_seq(), self.session_tag, b"")
                    try:
                        self._transport.sendto(ka, self.peer_addr)
                    except Exception:
                        pass

                # 4. Peer timeout (25s silence -> disconnect)
                if (now - self._last_rx_ts) >= 25.0:
                    if self.on_disconnect:
                        self.on_disconnect("UDP P2P 连接超时")
                    await self.close()
                    return
        except asyncio.CancelledError:
            pass

    async def close(self) -> None:
        if self.closed:
            return
        self.closed = True
        for t in self._bg_tasks:
            t.cancel()
        self._bg_tasks.clear()
        for fut in self._stun_waiters.values():
            if not fut.done():
                fut.cancel()
        self._stun_waiters.clear()
        if self._transport:
            try:
                self._transport.close()
            except Exception:
                pass
            self._transport = None

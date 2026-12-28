#!/usr/bin/env python3
"""
High-Speed Win32 BitBlt Screen Capturer + LDF2 Dirty-Tile Delta Encoder + Adaptive Flow Control
===============================================================================================
Eliminates cross-LAN lag via:
  1. Win32 `gdi32.BitBlt` + `CreateDIBSection` zero-copy capture (~4-7 ms vs ~28 ms `PIL.ImageGrab`).
  2. `LDF2` 24-byte header + 64x64 NumPy dirty-rectangle delta tiling:
     - Pure cursor movement sends a 24-byte header-only packet (`tile_count = 0`, 0 image bytes).
     - Typing / coding / UI clicks typically transmit 2-10 KB instead of 80-150 KB full frames.
     - Large scrolls / full changes auto-switch to a single keyframe + idle sharpness refinement.
  3. Sliding-window `frame_ack` flow control (`in_flight <= 2`) + EWMA RTT AIMD quality/resolution scaling.
"""

from __future__ import annotations

import ctypes
from ctypes import wintypes
import hashlib
import io
import struct
import sys
import threading
import time
from typing import Optional

import numpy as np
from PIL import Image, ImageGrab

try:
    import cv2  # type: ignore

    HAS_CV2 = True
except Exception:
    cv2 = None
    HAS_CV2 = False

IS_WINDOWS = sys.platform == "win32"

LDF1_MAGIC = b"LDF1"
LDF2_MAGIC = b"LDF2"
LDF2_HEADER_SIZE = 24
LDF2_TILE_HEADER_SIZE = 12

FLAG_CURSOR_VISIBLE = 0x0001
FLAG_IS_KEYFRAME = 0x0002

if IS_WINDOWS:
    _user32 = ctypes.windll.user32
    _gdi32 = ctypes.windll.gdi32
    SRCCOPY = 0x00CC0020
    DIB_RGB_COLORS = 0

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

    class BITMAPINFO(ctypes.Structure):
        _fields_ = [("bmiHeader", BITMAPINFOHEADER), ("bmiColors", wintypes.DWORD * 3)]

    _gdi32.CreateDIBSection.argtypes = [
        wintypes.HDC,
        ctypes.POINTER(BITMAPINFO),
        wintypes.UINT,
        ctypes.POINTER(ctypes.c_void_p),
        wintypes.HANDLE,
        wintypes.DWORD,
    ]
    _gdi32.CreateDIBSection.restype = wintypes.HBITMAP


def get_screen_and_cursor_fast() -> tuple[int, int, float, float]:
    if not IS_WINDOWS:
        return (1440, 900, 0.5, 0.5)
    w = max(1, int(_user32.GetSystemMetrics(0)))
    h = max(1, int(_user32.GetSystemMetrics(1)))
    pt = wintypes.POINT()
    if _user32.GetCursorPos(ctypes.byref(pt)):
        nx = min(1.0, max(0.0, pt.x / w))
        ny = min(1.0, max(0.0, pt.y / h))
    else:
        nx, ny = 0.5, 0.5
    return (w, h, nx, ny)


class FastWin32Capturer:
    """Thread-safe Win32 GDI BitBlt screen grabber returning a contiguous BGR numpy array."""

    def __init__(self) -> None:
        self._lock = threading.Lock()
        self._width = 0
        self._height = 0
        self._memdc = None
        self._hbmp = None
        self._old_obj = None
        self._bits_ptr = ctypes.c_void_p()

    def _release_gdi(self) -> None:
        if not IS_WINDOWS:
            return
        if self._memdc and self._old_obj:
            try:
                _gdi32.SelectObject(self._memdc, self._old_obj)
            except Exception:
                pass
            self._old_obj = None
        if self._hbmp:
            try:
                _gdi32.DeleteObject(self._hbmp)
            except Exception:
                pass
            self._hbmp = None
        if self._memdc:
            try:
                _gdi32.DeleteDC(self._memdc)
            except Exception:
                pass
            self._memdc = None
        self._width = 0
        self._height = 0

    def _ensure_dib(self, hdc_screen: int, w: int, h: int) -> bool:
        if self._memdc and self._hbmp and self._width == w and self._height == h:
            return True
        self._release_gdi()
        memdc = _gdi32.CreateCompatibleDC(hdc_screen)
        if not memdc:
            return False
        bmi = BITMAPINFO()
        bmi.bmiHeader.biSize = ctypes.sizeof(BITMAPINFOHEADER)
        bmi.bmiHeader.biWidth = w
        bmi.bmiHeader.biHeight = -h  # top-down DIB
        bmi.bmiHeader.biPlanes = 1
        bmi.bmiHeader.biBitCount = 32
        bmi.bmiHeader.biCompression = 0  # BI_RGB
        bits_ptr = ctypes.c_void_p()
        hbmp = _gdi32.CreateDIBSection(memdc, ctypes.byref(bmi), DIB_RGB_COLORS, ctypes.byref(bits_ptr), None, 0)
        if not hbmp or not bits_ptr.value:
            _gdi32.DeleteDC(memdc)
            return False
        old_obj = _gdi32.SelectObject(memdc, hbmp)
        self._memdc = memdc
        self._hbmp = hbmp
        self._old_obj = old_obj
        self._bits_ptr = bits_ptr
        self._width = w
        self._height = h
        return True

    def grab_bgr(self) -> tuple[np.ndarray, int, int, float, float]:
        sw, sh, cx, cy = get_screen_and_cursor_fast()
        if IS_WINDOWS:
            with self._lock:
                hdc = _user32.GetDC(0)
                if hdc:
                    try:
                        if self._ensure_dib(hdc, sw, sh):
                            ok = _gdi32.BitBlt(self._memdc, 0, 0, sw, sh, hdc, 0, 0, SRCCOPY)
                            if ok:
                                raw_size = sw * sh * 4
                                buf = (ctypes.c_ubyte * raw_size).from_address(self._bits_ptr.value)
                                bgra = np.frombuffer(buf, dtype=np.uint8).reshape((sh, sw, 4))
                                bgr = bgra[:, :, :3].copy()
                                return bgr, sw, sh, cx, cy
                    except Exception:
                        self._release_gdi()
                    finally:
                        _user32.ReleaseDC(0, hdc)

        # Fallback to PIL ImageGrab
        shot = ImageGrab.grab()
        if shot.mode != "RGB":
            shot = shot.convert("RGB")
        rgb = np.asarray(shot, dtype=np.uint8)
        return rgb[:, :, ::-1].copy(), sw, sh, cx, cy

    def close(self) -> None:
        with self._lock:
            self._release_gdi()


_SHARED_CAPTURER = FastWin32Capturer()


def _resize_bgr(bgr: np.ndarray, max_width: int) -> np.ndarray:
    h, w = bgr.shape[:2]
    if w <= max_width:
        return bgr
    ratio = max_width / float(w)
    nw = max(16, int(round(w * ratio)))
    nh = max(16, int(round(h * ratio)))
    # Keep even dimensions for clean tiling
    nw -= nw % 2
    nh -= nh % 2
    if HAS_CV2:
        return cv2.resize(bgr, (nw, nh), interpolation=cv2.INTER_AREA)
    rgb = bgr[:, :, ::-1]
    im = Image.fromarray(rgb, mode="RGB").resize((nw, nh), Image.Resampling.BILINEAR)
    return np.asarray(im, dtype=np.uint8)[:, :, ::-1]


def _encode_jpeg_bgr(bgr: np.ndarray, quality: int) -> bytes:
    q = max(25, min(92, int(quality)))
    if HAS_CV2:
        ok, buf = cv2.imencode(".jpg", bgr, [int(cv2.IMWRITE_JPEG_QUALITY), q])
        if ok:
            return buf.tobytes()
    rgb = bgr[:, :, ::-1]
    im = Image.fromarray(rgb, mode="RGB")
    out = io.BytesIO()
    im.save(out, format="JPEG", quality=q, subsampling=1)
    return out.getvalue()


def _merge_dirty_grid(dirty_mask: np.ndarray, tile_size: int, frame_w: int, frame_h: int) -> list[tuple[int, int, int, int]]:
    """Merges boolean dirty grid (rows, cols) into compact non-overlapping pixel rectangles (x, y, w, h)."""
    rows, cols = dirty_mask.shape
    row_runs: list[list[tuple[int, int]]] = []
    for r in range(rows):
        runs: list[tuple[int, int]] = []
        c = 0
        while c < cols:
            if dirty_mask[r, c]:
                start = c
                while c < cols and dirty_mask[r, c]:
                    c += 1
                runs.append((start, c))
            else:
                c += 1
        row_runs.append(runs)

    # Merge vertically identical horizontal runs
    active: dict[tuple[int, int], tuple[int, int]] = {}  # (c0, c1) -> (r0, r1)
    finished: list[tuple[int, int, int, int]] = []
    for r, runs in enumerate(row_runs):
        run_set = set(runs)
        for key in list(active.keys()):
            if key not in run_set:
                r0, r1 = active.pop(key)
                finished.append((key[0], r0, key[1], r1))
        for key in runs:
            if key in active:
                r0, _ = active[key]
                active[key] = (r0, r + 1)
            else:
                active[key] = (r, r + 1)
    for key, (r0, r1) in active.items():
        finished.append((key[0], r0, key[1], r1))

    # Convert grid coordinates to pixel coordinates
    rects: list[tuple[int, int, int, int]] = []
    for c0, r0, c1, r1 in finished:
        x0 = c0 * tile_size
        y0 = r0 * tile_size
        x1 = min(frame_w, c1 * tile_size)
        y1 = min(frame_h, r1 * tile_size)
        if x1 > x0 and y1 > y0:
            rects.append((x0, y0, x1 - x0, y1 - y0))

    # If overly fragmented (> 14 rects), collapse into bounding box of all dirty pixels
    if len(rects) > 14:
        min_x = min(r[0] for r in rects)
        min_y = min(r[1] for r in rects)
        max_x = max(r[0] + r[2] for r in rects)
        max_y = max(r[1] + r[3] for r in rects)
        return [(min_x, min_y, max_x - min_x, max_y - min_y)]
    return rects


def encode_ldf1_frame(max_width: int, jpeg_quality: int, seq: int) -> tuple[bytes, bytes]:
    """Fast BitBlt + OpenCV/PIL LDF1 frame encoder (100% compatible with LapDuo v1.0-v1.2)."""
    bgr, screen_w, screen_h, cursor_nx, cursor_ny = _SHARED_CAPTURER.grab_bgr()
    scaled = _resize_bgr(bgr, max_width)
    jpeg_bytes = _encode_jpeg_bgr(scaled, jpeg_quality)
    digest = hashlib.blake2b(jpeg_bytes, digest_size=8).digest()
    cx_u16 = min(65535, max(0, int(round(cursor_nx * 65535.0))))
    cy_u16 = min(65535, max(0, int(round(cursor_ny * 65535.0))))
    header = struct.pack(">4sHHHHII", LDF1_MAGIC, min(65535, screen_w), min(65535, screen_h), cx_u16, cy_u16, seq & 0xFFFFFFFF, 1)
    return header + jpeg_bytes, digest


class LDF2TileEncoder:
    """Stateful per-client LDF2 dirty-rectangle delta encoder with idle sharpness refinement."""

    def __init__(self, tile_size: int = 64, allow_refinement: bool = True) -> None:
        self.tile_size = tile_size
        self.allow_refinement = allow_refinement
        self._prev_bgr: Optional[np.ndarray] = None
        self._last_cursor: tuple[int, int] = (-1, -1)
        self._last_change_ts: float = 0.0
        self._last_sent_ts: float = 0.0
        self._last_quality: int = 72
        self._needs_refinement: bool = False
        self._force_keyframe: bool = True

    def request_keyframe(self) -> None:
        self._force_keyframe = True

    def encode_next(
        self,
        max_width: int,
        jpeg_quality: int,
        seq: int,
        bgr_override: Optional[tuple[np.ndarray, int, int, float, float]] = None,
    ) -> Optional[bytes]:
        if bgr_override is not None:
            bgr, screen_w, screen_h, cursor_nx, cursor_ny = bgr_override
        else:
            bgr, screen_w, screen_h, cursor_nx, cursor_ny = _SHARED_CAPTURER.grab_bgr()

        scaled = _resize_bgr(bgr, max_width)
        frame_h, frame_w = scaled.shape[:2]
        cx_u16 = min(65535, max(0, int(round(cursor_nx * 65535.0))))
        cy_u16 = min(65535, max(0, int(round(cursor_ny * 65535.0))))
        now = time.monotonic()

        # Check if full keyframe is required
        need_keyframe = (
            self._force_keyframe
            or self._prev_bgr is None
            or self._prev_bgr.shape != scaled.shape
        )

        # Idle sharpness refinement: only on fast links (disabled on relay to avoid large burst frames)
        if (
            self.allow_refinement
            and not need_keyframe
            and self._needs_refinement
            and (now - self._last_change_ts) >= 0.45
            and jpeg_quality < 72
        ):
            self._prev_bgr = scaled
            self._last_cursor = (cx_u16, cy_u16)
            self._last_sent_ts = now
            self._last_quality = 76
            self._needs_refinement = False
            jpeg = _encode_jpeg_bgr(scaled, 76)
            return self._pack_ldf2(
                screen_w, screen_h, frame_w, frame_h, cx_u16, cy_u16, seq,
                flags=FLAG_CURSOR_VISIBLE | FLAG_IS_KEYFRAME,
                tiles=[(0, 0, frame_w, frame_h, jpeg)],
            )

        if need_keyframe:
            self._force_keyframe = False
            self._prev_bgr = scaled
            self._last_cursor = (cx_u16, cy_u16)
            self._last_change_ts = now
            self._last_sent_ts = now
            self._last_quality = jpeg_quality
            self._needs_refinement = jpeg_quality < 66
            jpeg = _encode_jpeg_bgr(scaled, jpeg_quality)
            return self._pack_ldf2(
                screen_w, screen_h, frame_w, frame_h, cx_u16, cy_u16, seq,
                flags=FLAG_CURSOR_VISIBLE | FLAG_IS_KEYFRAME,
                tiles=[(0, 0, frame_w, frame_h, jpeg)],
            )

        # Fast 2x2 subsampled pixel diff on tile grid
        prev = self._prev_bgr
        assert prev is not None
        sub_curr = scaled[::2, ::2].astype(np.int16)
        sub_prev = prev[::2, ::2].astype(np.int16)
        diff_max = np.abs(sub_curr - sub_prev).max(axis=2)  # (h/2, w/2)

        sub_tile = max(8, self.tile_size // 2)
        sh, sw = diff_max.shape
        rows = (sh + sub_tile - 1) // sub_tile
        cols = (sw + sub_tile - 1) // sub_tile
        dirty_mask = np.zeros((rows, cols), dtype=bool)
        for r in range(rows):
            y0 = r * sub_tile
            y1 = min(sh, y0 + sub_tile)
            for c in range(cols):
                x0 = c * sub_tile
                x1 = min(sw, x0 + sub_tile)
                # Threshold 7 filters subtle capture jitter while preserving crisp text & cursor/UI updates
                if int(diff_max[y0:y1, x0:x1].max()) > 7:
                    dirty_mask[r, c] = True

        dirty_cells = int(dirty_mask.sum())
        total_cells = rows * cols
        cursor_moved = (cx_u16, cy_u16) != self._last_cursor

        if dirty_cells == 0:
            # On relay links, avoid flooding 24-byte cursor-only packets (client renders local pointer smoothly)
            heartbeat_interval = 0.65 if self.allow_refinement else 1.8
            if (self.allow_refinement and cursor_moved) or (now - self._last_sent_ts) >= heartbeat_interval:
                self._last_cursor = (cx_u16, cy_u16)
                self._last_sent_ts = now
                return self._pack_ldf2(
                    screen_w, screen_h, frame_w, frame_h, cx_u16, cy_u16, seq,
                    flags=FLAG_CURSOR_VISIBLE,
                    tiles=[],
                )
            return None

        self._prev_bgr = scaled
        self._last_cursor = (cx_u16, cy_u16)
        self._last_change_ts = now
        self._last_sent_ts = now
        self._last_quality = jpeg_quality
        self._needs_refinement = jpeg_quality < 68

        # If > 58% of screen changed, emit a clean single keyframe
        if (dirty_cells / max(1, total_cells)) > 0.58:
            kf_q = max(52, min(74, jpeg_quality))
            jpeg = _encode_jpeg_bgr(scaled, kf_q)
            return self._pack_ldf2(
                screen_w, screen_h, frame_w, frame_h, cx_u16, cy_u16, seq,
                flags=FLAG_CURSOR_VISIBLE | FLAG_IS_KEYFRAME,
                tiles=[(0, 0, frame_w, frame_h, jpeg)],
            )

        rects = _merge_dirty_grid(dirty_mask, self.tile_size, frame_w, frame_h)
        # Dirty tiles are tiny (2-10 KB): boost quality (+14, floor 68) so text stays razor-sharp!
        tile_q = min(82, max(68, jpeg_quality + 14))
        encoded_tiles: list[tuple[int, int, int, int, bytes]] = []
        for x, y, w, h in rects:
            crop = scaled[y : y + h, x : x + w]
            encoded_tiles.append((x, y, w, h, _encode_jpeg_bgr(crop, tile_q)))

        return self._pack_ldf2(
            screen_w, screen_h, frame_w, frame_h, cx_u16, cy_u16, seq,
            flags=FLAG_CURSOR_VISIBLE,
            tiles=encoded_tiles,
        )

    @staticmethod
    def _pack_ldf2(
        screen_w: int,
        screen_h: int,
        frame_w: int,
        frame_h: int,
        cx_u16: int,
        cy_u16: int,
        seq: int,
        flags: int,
        tiles: list[tuple[int, int, int, int, bytes]],
    ) -> bytes:
        header = struct.pack(
            ">4sHHHHHHIHH",
            LDF2_MAGIC,
            min(65535, screen_w),
            min(65535, screen_h),
            min(65535, frame_w),
            min(65535, frame_h),
            cx_u16,
            cy_u16,
            seq & 0xFFFFFFFF,
            flags & 0xFFFF,
            len(tiles) & 0xFFFF,
        )
        if not tiles:
            return header
        parts = [header]
        for x, y, w, h, data in tiles:
            parts.append(struct.pack(">HHHHI", x, y, w, h, len(data)))
            parts.append(data)
        return b"".join(parts)


class AdaptiveFlowController:
    """Sliding-window `frame_ack` congestion control + EWMA RTT adaptive bitrate/resolution.
    Tracks ONLY genuinely sent unacked frames in `_unacked` (immune to skipped idle seq gaps!)."""

    def __init__(self, supports_ack: bool = False, is_relay: bool = False, max_in_flight: int = 3) -> None:
        self.supports_ack = supports_ack
        self.is_relay = is_relay
        self.max_in_flight = max(1, max_in_flight)
        self.last_sent_seq: int = 0
        self.last_acked_seq: int = 0
        self.ewma_rtt_ms: float = 220.0 if is_relay else 45.0
        self._unacked: dict[int, float] = {}
        self._last_send_ts: float = 0.0
        # Keep crisp readable desktop width even on 4G relay (never crush down to blurry 864px!)
        self._locked_width: int = 1200 if is_relay else 1440
        self._last_width_change_ts: float = 0.0
        self.quality_preset: str = "auto"  # "auto" | "smooth" | "hd"

    @property
    def in_flight(self) -> int:
        return len(self._unacked)

    def can_send(self, now: Optional[float] = None) -> bool:
        if not self.supports_ack:
            return True
        t = time.monotonic() if now is None else now
        # Expire stale unacked entries older than 1.4s without deadlocking or falsely punishing RTT
        stale_cutoff = t - 1.4
        for k in [seq for seq, ts in self._unacked.items() if ts < stale_cutoff]:
            self._unacked.pop(k, None)
        return len(self._unacked) < self.max_in_flight

    def mark_sent(self, seq: int, now: Optional[float] = None, track_ack: bool = True) -> None:
        t = time.monotonic() if now is None else now
        self.last_sent_seq = seq
        self._last_send_ts = t
        if track_ack:
            self._unacked[seq] = t
            if len(self._unacked) > 24:
                oldest = sorted(self._unacked.keys())[:-12]
                for k in oldest:
                    self._unacked.pop(k, None)

    def on_ack(self, seq: int, now: Optional[float] = None) -> None:
        t = time.monotonic() if now is None else now
        if seq > self.last_acked_seq:
            self.last_acked_seq = seq
        sent_at = self._unacked.pop(seq, None)
        # Cumulative ACK: prune any older unacked frame seqs <= seq
        for k in [s for s in self._unacked.keys() if s <= seq]:
            self._unacked.pop(k, None)
        if sent_at is not None:
            sample_ms = max(2.0, min(1800.0, (t - sent_at) * 1000.0))
            self.ewma_rtt_ms = self.ewma_rtt_ms * 0.72 + sample_ms * 0.28

    def _stabilize_width(self, desired_width: int) -> int:
        """Hysteresis guard: avoid oscillating frame width on small RTT jitter (prevents redundant full keyframes)."""
        now = time.monotonic()
        if desired_width != self._locked_width and (now - self._last_width_change_ts) >= 8.0:
            self._locked_width = desired_width
            self._last_width_change_ts = now
        return self._locked_width

    def recommended_params(self, requested_fps: int, requested_quality: int) -> tuple[int, int, int]:
        """Returns (max_width, jpeg_quality, target_fps) adapted to live RTT and preset."""
        rtt = self.ewma_rtt_ms

        if self.quality_preset == "hd":
            w = 1440 if rtt < 160 else 1280
            return (self._stabilize_width(w), min(84, max(70, requested_quality)), min(28, max(16, requested_fps)))

        if self.quality_preset == "smooth":
            w = 1200 if rtt < 160 else 1120
            return (self._stabilize_width(w), 56 if rtt < 160 else 50, min(32, max(18, requested_fps)))

        # Auto AIMD profile: preserve sharp text (min 1152-1200px, q >= 54; dirty tiles auto-boost to q68-82!)
        if self.is_relay:
            if rtt < 260:
                return (self._stabilize_width(1280), 60, min(20, requested_fps))
            if rtt < 500:
                return (self._stabilize_width(1200), 56, min(16, requested_fps))
            return (self._stabilize_width(1152), 54, min(14, requested_fps))

        if rtt < 60:
            return (self._stabilize_width(1440), min(78, max(68, requested_quality)), min(35, max(24, requested_fps)))
        if rtt < 160:
            return (self._stabilize_width(1280), min(68, max(58, requested_quality)), min(26, requested_fps))
        if rtt < 350:
            return (self._stabilize_width(1200), 58, min(20, requested_fps))
        return (self._stabilize_width(1152), 54, min(14, requested_fps))

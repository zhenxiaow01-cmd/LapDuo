#!/usr/bin/env python3
"""
Zero-Dependency Windows `winmm.dll` Real-Time `LDA1` Audio Player (`LapDuoDesktop 3.0`)
=======================================================================================
Decodes 24 kHz mono IMA ADPCM (`LDA1`) frames and streams them smoothly to the local PC speaker
via native Win32 `waveOut` API — adds 0 KB of external DLLs to `LapDuoDesktop.exe`.
"""

from __future__ import annotations

import ctypes
from ctypes import wintypes
import queue
import struct
import sys
import threading

IS_WINDOWS = sys.platform == "win32"
LDA1_MAGIC = b"LDA1"

_INDEX_TABLE = (
    -1, -1, -1, -1, 2, 4, 6, 8,
    -1, -1, -1, -1, 2, 4, 6, 8,
)
_STEP_TABLE = (
    7, 8, 9, 10, 11, 12, 13, 14, 16, 17,
    19, 21, 23, 25, 28, 31, 34, 37, 41, 45,
    50, 55, 60, 66, 73, 80, 88, 97, 107, 118,
    130, 143, 157, 173, 190, 209, 230, 253, 279, 307,
    337, 371, 408, 449, 494, 544, 598, 658, 724, 796,
    876, 963, 1060, 1166, 1282, 1411, 1552, 1707, 1878, 2066,
    2272, 2499, 2749, 3024, 3327, 3660, 4026, 4428, 4871, 5358,
    5894, 6484, 7132, 7845, 8630, 9493, 10442, 11487, 12635, 13899,
    15289, 16818, 18500, 20350, 22385, 24623, 27086, 29794, 32767,
)


def decode_lda1_to_pcm16(data: bytes) -> tuple[int, bytes] | None:
    if len(data) <= 16 or data[:4] != LDA1_MAGIC:
        return None
    _, sr, _ch, codec, _seq, pred, step_idx, _res = struct.unpack(">4sHBBIhBB", data[:16])
    payload = data[16:]
    if codec == 0:
        return sr, payload
    if codec != 1:
        return None
    predictor = int(pred)
    idx = max(0, min(88, int(step_idx)))
    out = bytearray(len(payload) * 4)
    pos = 0
    for byte in payload:
        for shift in (0, 4):
            nib = (byte >> shift) & 0x0F
            step = _STEP_TABLE[idx]
            delta = step >> 3
            if nib & 4:
                delta += step
            if nib & 2:
                delta += step >> 1
            if nib & 1:
                delta += step >> 2
            predictor = predictor - delta if (nib & 8) else predictor + delta
            if predictor > 32767:
                predictor = 32767
            elif predictor < -32768:
                predictor = -32768
            idx += _INDEX_TABLE[nib]
            if idx < 0:
                idx = 0
            elif idx > 88:
                idx = 88
            struct.pack_into("<h", out, pos, predictor)
            pos += 2
    return sr, bytes(out)


if IS_WINDOWS:
    winmm = ctypes.windll.winmm
    WAVE_MAPPER = 0xFFFFFFFF
    WAVE_FORMAT_PCM = 1
    WHDR_DONE = 0x00000001

    class WAVEFORMATEX(ctypes.Structure):
        _fields_ = [
            ("wFormatTag", wintypes.WORD),
            ("nChannels", wintypes.WORD),
            ("nSamplesPerSec", wintypes.DWORD),
            ("nAvgBytesPerSec", wintypes.DWORD),
            ("nBlockAlign", wintypes.WORD),
            ("wBitsPerSample", wintypes.WORD),
            ("cbSize", wintypes.WORD),
        ]

    class WAVEHDR(ctypes.Structure):
        _fields_ = [
            ("lpData", ctypes.c_char_p),
            ("dwBufferLength", wintypes.DWORD),
            ("dwBytesRecorded", wintypes.DWORD),
            ("dwUser", ctypes.c_void_p),
            ("dwFlags", wintypes.DWORD),
            ("dwLoops", wintypes.DWORD),
            ("lpNext", ctypes.c_void_p),
            ("reserved", ctypes.c_void_p),
        ]


class WinMMRemoteAudioPlayer:
    """Thread-safe native Windows waveOut PCM player for `LDA1` audio frames."""

    def __init__(self) -> None:
        self._q: queue.Queue[bytes] = queue.Queue(maxsize=12)
        self._stop_evt = threading.Event()
        self._thread: threading.Thread | None = None
        self._enabled = False

    def start(self) -> None:
        if not IS_WINDOWS or self._enabled:
            return
        self._enabled = True
        self._stop_evt.clear()
        self._thread = threading.Thread(target=self._loop, name="LapDuoDesktopAudio", daemon=True)
        self._thread.start()

    def stop(self) -> None:
        self._enabled = False
        self._stop_evt.set()
        while not self._q.empty():
            try:
                self._q.get_nowait()
            except queue.Empty:
                break

    def enqueue(self, lda1_bytes: bytes) -> None:
        if not self._enabled:
            return
        if self._q.full():
            try:
                self._q.get_nowait()
            except queue.Empty:
                pass
        try:
            self._q.put_nowait(lda1_bytes)
        except queue.Full:
            pass

    def _loop(self) -> None:
        hwo = ctypes.c_void_p()
        cur_sr = 0
        inflight: list[tuple[WAVEHDR, ctypes.Array]] = []

        def close_device() -> None:
            nonlocal cur_sr
            if hwo.value:
                try:
                    winmm.waveOutReset(hwo)
                    for hdr, _buf in inflight:
                        winmm.waveOutUnprepareHeader(hwo, ctypes.byref(hdr), ctypes.sizeof(WAVEHDR))
                    inflight.clear()
                    winmm.waveOutClose(hwo)
                except Exception:
                    pass
                hwo.value = None
                cur_sr = 0

        def open_device(sr: int) -> bool:
            nonlocal cur_sr
            close_device()
            wfx = WAVEFORMATEX()
            wfx.wFormatTag = WAVE_FORMAT_PCM
            wfx.nChannels = 1
            wfx.nSamplesPerSec = sr
            wfx.wBitsPerSample = 16
            wfx.nBlockAlign = 2
            wfx.nAvgBytesPerSec = sr * 2
            wfx.cbSize = 0
            rc = winmm.waveOutOpen(ctypes.byref(hwo), WAVE_MAPPER, ctypes.byref(wfx), 0, 0, 0)
            if rc == 0:
                cur_sr = sr
                return True
            return False

        try:
            while not self._stop_evt.is_set():
                try:
                    raw = self._q.get(timeout=0.1)
                except queue.Empty:
                    continue
                decoded = decode_lda1_to_pcm16(raw)
                if decoded is None:
                    continue
                sr, pcm = decoded
                if not pcm:
                    continue
                if sr != cur_sr or not hwo.value:
                    if not open_device(sr):
                        continue

                # Reclaim completed buffers
                still_busy: list[tuple[WAVEHDR, ctypes.Array]] = []
                for hdr, buf in inflight:
                    if hdr.dwFlags & WHDR_DONE:
                        winmm.waveOutUnprepareHeader(hwo, ctypes.byref(hdr), ctypes.sizeof(WAVEHDR))
                    else:
                        still_busy.append((hdr, buf))
                inflight = still_busy

                if len(inflight) >= 8:
                    continue

                cbuf = ctypes.create_string_buffer(pcm, len(pcm))
                hdr = WAVEHDR()
                hdr.lpData = ctypes.cast(cbuf, ctypes.c_char_p)
                hdr.dwBufferLength = len(pcm)
                if winmm.waveOutPrepareHeader(hwo, ctypes.byref(hdr), ctypes.sizeof(WAVEHDR)) == 0:
                    if winmm.waveOutWrite(hwo, ctypes.byref(hdr), ctypes.sizeof(WAVEHDR)) == 0:
                        inflight.append((hdr, cbuf))
                    else:
                        winmm.waveOutUnprepareHeader(hwo, ctypes.byref(hdr), ctypes.sizeof(WAVEHDR))
        finally:
            close_device()

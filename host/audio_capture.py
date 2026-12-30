#!/usr/bin/env python3
"""
Low-Latency Windows System Audio Loopback Capture & `LDA1` IMA ADPCM Encoder (`LapDuo 3.0`)
===========================================================================================
- Uses `pyaudiowpatch` WASAPI Loopback to capture Windows default speaker output with zero virtual cables.
- Resamples smoothly to 24 kHz mono and encodes 20 ms chunks (480 samples -> 240 bytes) using standard
  4-bit IMA ADPCM matching `Packages/LapDuoCore/Sources/LapDuoCore/Audio/LapDuoAudioCodec.swift` bit-for-bit.
- Shared `SystemAudioBroadcaster`: stays completely dormant (0% CPU) until at least one client subscribes,
  auto-throttles pure silence, and auto-recovers on speaker/headphone device switch.
"""

from __future__ import annotations

import asyncio
import struct
import threading
import time
from typing import Callable

import numpy as np

try:
    import pyaudiowpatch as pyaudio
    WASAPI_AVAILABLE = True
except Exception:
    pyaudio = None
    WASAPI_AVAILABLE = False

LDA1_MAGIC = b"LDA1"
TARGET_SAMPLE_RATE = 24000
FRAME_SAMPLES = 480  # 20ms at 24kHz -> 240 bytes ADPCM (~12 KB/s)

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


def ima_adpcm_encode(samples: list[int], initial_predictor: int = 0, initial_step_index: int = 0) -> tuple[bytes, int, int]:
    """Encode 16-bit signed mono PCM samples into 4-bit IMA ADPCM (low nibble first)."""
    predictor = int(initial_predictor)
    step_index = max(0, min(88, int(initial_step_index)))
    out = bytearray((len(samples) + 1) // 2)
    out_idx = 0
    low_nib: int | None = None

    step_table = _STEP_TABLE
    index_table = _INDEX_TABLE

    for sample in samples:
        step = step_table[step_index]
        diff = int(sample) - predictor
        nibble = 0
        if diff < 0:
            nibble = 8
            diff = -diff

        delta = step >> 3
        if diff >= step:
            nibble |= 4
            diff -= step
            delta += step
        if diff >= (step >> 1):
            nibble |= 2
            diff -= (step >> 1)
            delta += (step >> 1)
        if diff >= (step >> 2):
            nibble |= 1
            delta += (step >> 2)

        if nibble & 8:
            predictor -= delta
        else:
            predictor += delta

        if predictor > 32767:
            predictor = 32767
        elif predictor < -32768:
            predictor = -32768

        step_index += index_table[nibble]
        if step_index < 0:
            step_index = 0
        elif step_index > 88:
            step_index = 88

        nib = nibble & 0x0F
        if low_nib is None:
            low_nib = nib
        else:
            out[out_idx] = low_nib | (nib << 4)
            out_idx += 1
            low_nib = None

    if low_nib is not None and out_idx < len(out):
        out[out_idx] = low_nib

    return bytes(out), predictor, step_index


def ima_adpcm_decode(adpcm_bytes: bytes, initial_predictor: int = 0, initial_step_index: int = 0) -> list[int]:
    """Decode 4-bit IMA ADPCM nibbles into 16-bit signed mono PCM samples (used by Desktop client & self-tests)."""
    predictor = int(initial_predictor)
    step_index = max(0, min(88, int(initial_step_index)))
    out: list[int] = []
    step_table = _STEP_TABLE
    index_table = _INDEX_TABLE

    for byte in adpcm_bytes:
        for shift in (0, 4):
            nibble = (byte >> shift) & 0x0F
            step = step_table[step_index]
            delta = step >> 3
            if nibble & 4:
                delta += step
            if nibble & 2:
                delta += step >> 1
            if nibble & 1:
                delta += step >> 2

            if nibble & 8:
                predictor -= delta
            else:
                predictor += delta

            if predictor > 32767:
                predictor = 32767
            elif predictor < -32768:
                predictor = -32768

            step_index += index_table[nibble]
            if step_index < 0:
                step_index = 0
            elif step_index > 88:
                step_index = 88

            out.append(predictor)
    return out


def pack_lda1_frame(
    samples_i16: list[int],
    sequence: int,
    sample_rate: int = TARGET_SAMPLE_RATE,
    predictor: int = 0,
    step_index: int = 0,
) -> tuple[bytes, int, int]:
    """Pack one `LDA1` frame (16-byte header + IMA ADPCM payload) carrying its exact starting predictor state."""
    adpcm, next_pred, next_idx = ima_adpcm_encode(samples_i16, predictor, step_index)
    header = struct.pack(
        ">4sHBBIhBB",
        LDA1_MAGIC,
        sample_rate & 0xFFFF,
        1,  # mono
        1,  # codec = IMA_ADPCM
        sequence & 0xFFFFFFFF,
        max(-32768, min(32767, predictor)),
        max(0, min(88, step_index)),
        0,
    )
    return header + adpcm, next_pred, next_idx


def _resample_to_24k_mono(pcm_bytes: bytes, src_rate: int, src_channels: int) -> np.ndarray:
    arr = np.frombuffer(pcm_bytes, dtype=np.int16)
    if arr.size == 0:
        return np.empty(0, dtype=np.int16)
    if src_channels > 1:
        usable = (arr.size // src_channels) * src_channels
        if usable == 0:
            return np.empty(0, dtype=np.int16)
        mono = arr[:usable].reshape(-1, src_channels).astype(np.float32).mean(axis=1)
    else:
        mono = arr.astype(np.float32)

    if src_rate == TARGET_SAMPLE_RATE:
        return np.clip(mono, -32768, 32767).astype(np.int16)

    # Fast exact 2:1 box-filter decimation for the most common 48kHz -> 24kHz Windows rate
    if src_rate == TARGET_SAMPLE_RATE * 2 and mono.size >= 2:
        even_len = (mono.size // 2) * 2
        down = 0.5 * (mono[:even_len:2] + mono[1:even_len:2])
        return np.clip(down, -32768, 32767).astype(np.int16)

    # General linear interpolation fallback (e.g. 44.1kHz / 96kHz)
    target_len = max(1, int(round(mono.size * TARGET_SAMPLE_RATE / float(src_rate))))
    x_old = np.linspace(0.0, 1.0, num=mono.size, endpoint=False)
    x_new = np.linspace(0.0, 1.0, num=target_len, endpoint=False)
    interp = np.interp(x_new, x_old, mono)
    return np.clip(interp, -32768, 32767).astype(np.int16)


class SystemAudioBroadcaster:
    """
    Reference-counted Windows WASAPI Loopback capture broadcaster.
    - 0% CPU when no remote client has audio enabled.
    - Fans out encoded `LDA1` bytes onto the asyncio event loop to all subscribed clients.
    """

    def __init__(self) -> None:
        self._lock = threading.Lock()
        self._subscribers: dict[str, tuple[asyncio.AbstractEventLoop, Callable[[bytes], None]]] = {}
        self._thread: threading.Thread | None = None
        self._stop_event = threading.Event()
        self.device_name: str = ""
        self.available: bool = self._probe_available()

    def _probe_available(self) -> bool:
        if not WASAPI_AVAILABLE or pyaudio is None:
            return False
        pa = None
        try:
            pa = pyaudio.PyAudio()
            lb = pa.get_default_wasapi_loopback()
            if lb:
                self.device_name = str(lb.get("name") or "WASAPI Loopback")
                return True
        except Exception:
            return False
        finally:
            if pa is not None:
                try:
                    pa.terminate()
                except Exception:
                    pass
        return False

    def subscribe(self, sub_id: str, loop: asyncio.AbstractEventLoop, callback: Callable[[bytes], None]) -> bool:
        if not self.available:
            self.available = self._probe_available()
        if not self.available:
            return False
        with self._lock:
            self._subscribers[sub_id] = (loop, callback)
            if self._thread is None or not self._thread.is_alive():
                self._stop_event.clear()
                self._thread = threading.Thread(target=self._capture_loop, name="LapDuoAudioLoopback", daemon=True)
                self._thread.start()
        return True

    def unsubscribe(self, sub_id: str) -> None:
        with self._lock:
            self._subscribers.pop(sub_id, None)
            if not self._subscribers:
                self._stop_event.set()

    def _broadcast(self, frame_bytes: bytes) -> None:
        with self._lock:
            items = list(self._subscribers.values())
        for loop, cb in items:
            if not loop.is_closed():
                try:
                    loop.call_soon_threadsafe(cb, frame_bytes)
                except Exception:
                    pass

    def _capture_loop(self) -> None:
        seq = 0
        while not self._stop_event.is_set():
            with self._lock:
                if not self._subscribers:
                    break
            pa = None
            stream = None
            try:
                pa = pyaudio.PyAudio()
                lb = pa.get_default_wasapi_loopback()
                if not lb:
                    time.sleep(0.8)
                    continue
                self.device_name = str(lb.get("name") or "WASAPI Loopback")
                src_rate = int(round(float(lb.get("defaultSampleRate") or 48000)))
                src_channels = max(1, int(lb.get("maxInputChannels") or 2))
                read_frames = max(256, int(round(src_rate * 0.02)))  # 20ms chunks

                stream = pa.open(
                    format=pyaudio.paInt16,
                    channels=src_channels,
                    rate=src_rate,
                    input=True,
                    input_device_index=int(lb["index"]),
                    frames_per_buffer=read_frames,
                )

                ring = np.empty(0, dtype=np.int16)
                predictor = 0
                step_index = 0
                silent_frames = 0

                while not self._stop_event.is_set():
                    with self._lock:
                        if not self._subscribers:
                            break
                    raw = stream.read(read_frames, exception_on_overflow=False)
                    mono_24k = _resample_to_24k_mono(raw, src_rate, src_channels)
                    if mono_24k.size == 0:
                        continue
                    ring = np.concatenate((ring, mono_24k))

                    while ring.size >= FRAME_SAMPLES:
                        chunk = ring[:FRAME_SAMPLES]
                        ring = ring[FRAME_SAMPLES:]

                        peak = int(np.max(np.abs(chunk)))
                        if peak < 28:
                            silent_frames += 1
                            # Allow 15 trailing silence frames (~300ms) for smooth decay, then pause TX to save bandwidth
                            if silent_frames > 15:
                                predictor = 0
                                step_index = 0
                                continue
                        else:
                            silent_frames = 0

                        seq = (seq + 1) & 0xFFFFFFFF
                        # Reset predictor on every frame boundary with exact initial state carried in header so
                        # even if a UDP packet drops over 5G, the next 20ms frame self-heals with ZERO click!
                        frame_bytes, predictor, step_index = pack_lda1_frame(
                            chunk.tolist(),
                            sequence=seq,
                            sample_rate=TARGET_SAMPLE_RATE,
                            predictor=predictor,
                            step_index=step_index,
                        )
                        self._broadcast(frame_bytes)
            except Exception:
                time.sleep(0.5)
            finally:
                if stream is not None:
                    try:
                        stream.stop_stream()
                        stream.close()
                    except Exception:
                        pass
                if pa is not None:
                    try:
                        pa.terminate()
                    except Exception:
                        pass

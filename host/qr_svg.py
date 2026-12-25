#!/usr/bin/env python3
"""
Pure-Python ISO/IEC 18004 QR Code Matrix & SVG Encoder (Byte Mode, ECC Level L, Versions 1..8).
Zero third-party packages required — enables `lapduo_host.py` to render scannable pairing QR codes
on any standard Python 3 installation.
"""

from __future__ import annotations

# (version): (total_codewords, ec_codewords_per_block, num_blocks, alignment_centers)
_VERSION_TABLE: dict[int, tuple[int, int, int, list[int]]] = {
    1: (26, 7, 1, []),
    2: (44, 10, 1, [6, 18]),
    3: (70, 15, 1, [6, 22]),
    4: (100, 20, 1, [6, 26]),
    5: (134, 26, 1, [6, 30]),
    6: (172, 18, 2, [6, 34]),
    7: (196, 20, 2, [6, 22, 38]),
    8: (242, 24, 2, [6, 24, 42]),
}

# GF(256) log/antilog tables with primitive polynomial 0x11D
_GF_EXP = [0] * 512
_GF_LOG = [0] * 256
_x = 1
for _i in range(255):
    _GF_EXP[_i] = _x
    _GF_LOG[_x] = _i
    _x <<= 1
    if _x & 0x100:
        _x ^= 0x11D
for _i in range(255, 512):
    _GF_EXP[_i] = _GF_EXP[_i - 255]


def _gf_mul(a: int, b: int) -> int:
    if a == 0 or b == 0:
        return 0
    return _GF_EXP[_GF_LOG[a] + _GF_LOG[b]]


def _rs_generator_poly(degree: int) -> list[int]:
    poly = [1]
    for i in range(degree):
        next_poly = [0] * (len(poly) + 1)
        root = _GF_EXP[i]
        for j, coeff in enumerate(poly):
            next_poly[j] ^= coeff
            next_poly[j + 1] ^= _gf_mul(coeff, root)
        poly = next_poly
    return poly


def _rs_remainder(data: list[int], ec_len: int) -> list[int]:
    gen = _rs_generator_poly(ec_len)
    rem = [0] * ec_len
    for byte in data:
        factor = byte ^ rem[0]
        rem = rem[1:] + [0]
        if factor != 0:
            for i in range(ec_len):
                rem[i] ^= _gf_mul(gen[i + 1], factor)
    return rem


def _pick_version(payload_len: int) -> int:
    for ver, (total_cw, ec_cw, blocks, _) in _VERSION_TABLE.items():
        data_cw = total_cw - ec_cw * blocks
        # Byte mode indicator (4 bits) + length (8 bits for v1..9) = 12 bits -> ~2 bytes overhead
        if payload_len + 2 <= data_cw:
            return ver
    raise ValueError(f"QR payload too long ({payload_len} bytes; max supported is 192 bytes)")


def _encode_codewords(payload: bytes, version: int) -> list[int]:
    total_cw, ec_cw, num_blocks, _ = _VERSION_TABLE[version]
    data_cw_total = total_cw - ec_cw * num_blocks

    bits: list[int] = []

    def push_bits(val: int, length: int) -> None:
        for shift in range(length - 1, -1, -1):
            bits.append((val >> shift) & 1)

    # Byte mode (0100) + 8-bit character count (for Version 1..9)
    push_bits(0b0100, 4)
    push_bits(len(payload), 8)
    for b in payload:
        push_bits(b, 8)

    max_bits = data_cw_total * 8
    terminator = min(4, max_bits - len(bits))
    push_bits(0, terminator)
    while len(bits) % 8 != 0:
        bits.append(0)

    data_bytes = [
        int("".join(str(bit) for bit in bits[i : i + 8]), 2)
        for i in range(0, len(bits), 8)
    ]
    pad_seq = [0xEC, 0x11]
    idx = 0
    while len(data_bytes) < data_cw_total:
        data_bytes.append(pad_seq[idx % 2])
        idx += 1

    # Split into equal blocks (Versions 1..8 Level L all have equal-sized blocks)
    block_size = data_cw_total // num_blocks
    data_blocks: list[list[int]] = []
    ec_blocks: list[list[int]] = []
    for b_idx in range(num_blocks):
        blk = data_bytes[b_idx * block_size : (b_idx + 1) * block_size]
        data_blocks.append(blk)
        ec_blocks.append(_rs_remainder(blk, ec_cw))

    interleaved: list[int] = []
    for col in range(block_size):
        for blk in data_blocks:
            interleaved.append(blk[col])
    for col in range(ec_cw):
        for eblk in ec_blocks:
            interleaved.append(eblk[col])
    return interleaved


def _format_bits_level_l(mask_id: int) -> int:
    # ECC Level L = 01
    data = (0b01 << 3) | (mask_id & 0b111)
    rem = data << 10
    poly = 0b10100110111
    for bit in range(14, 9, -1):
        if rem & (1 << bit):
            rem ^= poly << (bit - 10)
    raw15 = ((data << 10) | rem) ^ 0x5412
    return raw15


def _version_bits(version: int) -> int:
    rem = version << 12
    poly = 0b1111100100101
    for bit in range(17, 11, -1):
        if rem & (1 << bit):
            rem ^= poly << (bit - 12)
    return (version << 12) | rem


def encode_qr_matrix(text: str) -> list[list[bool]]:
    payload = text.encode("utf-8")
    ver = _pick_version(len(payload))
    size = 17 + 4 * ver
    grid: list[list[int | None]] = [[None] * size for _ in range(size)]
    reserved = [[False] * size for _ in range(size)]

    def set_func(r: int, c: int, dark: bool) -> None:
        if 0 <= r < size and 0 <= c < size:
            grid[r][c] = 1 if dark else 0
            reserved[r][c] = True

    def place_finder(top: int, left: int) -> None:
        for dr in range(-1, 8):
            for dc in range(-1, 8):
                r, c = top + dr, left + dc
                if not (0 <= r < size and 0 <= c < size):
                    continue
                in_outer = 0 <= dr <= 6 and 0 <= dc <= 6
                on_border = dr in (0, 6) or dc in (0, 6)
                in_core = 2 <= dr <= 4 and 2 <= dc <= 4
                set_func(r, c, in_outer and (on_border or in_core))

    place_finder(0, 0)
    place_finder(0, size - 7)
    place_finder(size - 7, 0)

    # Alignment patterns
    centers = _VERSION_TABLE[ver][3]
    for ar in centers:
        for ac in centers:
            if reserved[ar][ac]:
                continue
            for dr in range(-2, 3):
                for dc in range(-2, 3):
                    dark = max(abs(dr), abs(dc)) in (0, 2)
                    set_func(ar + dr, ac + dc, dark)

    # Timing patterns
    for i in range(8, size - 8):
        if not reserved[6][i]:
            set_func(6, i, i % 2 == 0)
        if not reserved[i][6]:
            set_func(i, 6, i % 2 == 0)

    # Dark module & reserve format info slots
    set_func(size - 8, 8, True)
    for i in range(9):
        if not reserved[8][i]:
            reserved[8][i] = True
            grid[8][i] = 0
        if not reserved[i][8]:
            reserved[i][8] = True
            grid[i][8] = 0
    for i in range(8):
        if not reserved[8][size - 1 - i]:
            reserved[8][size - 1 - i] = True
            grid[8][size - 1 - i] = 0
        if not reserved[size - 1 - i][8]:
            reserved[size - 1 - i][8] = True
            grid[size - 1 - i][8] = 0

    if ver >= 7:
        vbits = _version_bits(ver)
        for i in range(18):
            bit = ((vbits >> i) & 1) == 1
            r = i // 3
            c = size - 11 + (i % 3)
            set_func(r, c, bit)
            set_func(c, r, bit)

    # Place data + ECC bits in standard upward/downward 2-column zig-zag
    codewords = _encode_codewords(payload, ver)
    bit_stream: list[int] = []
    for cw in codewords:
        for shift in range(7, -1, -1):
            bit_stream.append((cw >> shift) & 1)

    bit_idx = 0
    upward = True
    col = size - 1
    while col > 0:
        if col == 6:
            col -= 1
        row_iter = range(size - 1, -1, -1) if upward else range(size)
        for row in row_iter:
            for dc in (0, -1):
                c = col + dc
                if not reserved[row][c]:
                    val = bit_stream[bit_idx] if bit_idx < len(bit_stream) else 0
                    bit_idx += 1
                    # Apply Mask 0: (row + c) % 2 == 0
                    if (row + c) % 2 == 0:
                        val ^= 1
                    grid[row][c] = val
        upward = not upward
        col -= 2

    # Write 15-bit Format Information for Level L + Mask 0
    fmt = _format_bits_level_l(0)
    fmt_bits = [(fmt >> i) & 1 for i in range(15)]  # LSB = bit 0 .. MSB = bit 14

    # Top-left copy
    tl_coords = [
        (8, 0), (8, 1), (8, 2), (8, 3), (8, 4), (8, 5), (8, 7), (8, 8),
        (7, 8), (5, 8), (4, 8), (3, 8), (2, 8), (1, 8), (0, 8),
    ]
    for bit_pos, (r, c) in enumerate(tl_coords):
        # MSB (bit 14) goes to (8,0); LSB (bit 0) goes to (0,8)
        grid[r][c] = fmt_bits[14 - bit_pos]

    # Split bottom-left & top-right copy
    for i in range(7):
        grid[size - 1 - i][8] = fmt_bits[14 - i]
    for i in range(8):
        grid[8][size - 8 + i] = fmt_bits[7 - i]

    return [[bool(cell) for cell in row] for row in grid]


def render_qr_svg(text: str, module_px: int = 6, quiet_zone: int = 3) -> str:
    matrix = encode_qr_matrix(text)
    n = len(matrix)
    total = (n + quiet_zone * 2) * module_px
    rects: list[str] = []
    for r, row in enumerate(matrix):
        y = (r + quiet_zone) * module_px
        for c, dark in enumerate(row):
            if dark:
                x = (c + quiet_zone) * module_px
                rects.append(f'<rect x="{x}" y="{y}" width="{module_px}" height="{module_px}"/>')
    body = "".join(rects)
    return (
        f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {total} {total}" '
        f'width="{total}" height="{total}" shape-rendering="crispEdges">'
        f'<rect width="100%" height="100%" fill="#FFFFFF" rx="14"/>'
        f'<g fill="#0A0C10">{body}</g></svg>'
    )

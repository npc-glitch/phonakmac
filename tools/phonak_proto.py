"""Packet framing for the Phonak LE control channel, decoded from a btsnoop capture.

Frame:  [N] 0a 00 09 00 [plen] [payload...] [crc32 LE]
  N    = number of bytes after N (header + payload + crc)
  crc  = CRC-32 (poly 0x04C11DB7, MSB-first, init/xorout 0xFFFFFFFF) computed
         over frame[3:-4] read as little-endian 32-bit words, zero-padded to a
         multiple of 4 (STM32-hardware-CRC style).
Mix slider: payload = 4e <seq> b5 00 01 <step 0..10> 01   (0 = all ambient, 10 = all media, 5 = 50/50)
"""
POLY = 0x04C11DB7


def crc32_words(data: bytes) -> int:
    data += b"\0" * (-len(data) % 4)
    c = 0xFFFFFFFF
    for i in range(0, len(data), 4):
        c ^= int.from_bytes(data[i:i + 4], "little")
        for _ in range(32):
            c = ((c << 1) ^ POLY) & 0xFFFFFFFF if c & 0x80000000 else (c << 1) & 0xFFFFFFFF
    return c ^ 0xFFFFFFFF


def frame(payload: bytes) -> bytes:
    body = bytes([0x0A, 0x00, 0x09, 0x00, len(payload)]) + payload
    crc_input = body[2:]  # frame[3:] once the length byte is prepended
    pkt = body + crc32_words(crc_input).to_bytes(4, "little")
    return bytes([len(pkt)]) + pkt


def mix_cmd(seq: int, step: int) -> bytes:
    assert 0 <= step <= 10
    return frame(bytes([0x4E, seq & 0xFF, 0xB5, 0x00, 0x01, step, 0x01]))


if __name__ == "__main__":
    # Packets captured from myPhonak (seq, step) -> bytes
    known = {
        (0x58, 4): "10 0a 00 09 00 07 4e 58 b5 00 01 04 01 41 00 11 eb",
        (0x4e, 0): "10 0a 00 09 00 07 4e 4e b5 00 01 00 01 08 34 29 c9",
        (0x62, 10): "10 0a 00 09 00 07 4e 62 b5 00 01 0a 01 f4 67 db 84",
        (0x56, 5): "10 0a 00 09 00 07 4e 56 b5 00 01 05 01 69 56 d7 1c",
    }
    for (seq, step), hx in known.items():
        got = mix_cmd(seq, step).hex(" ")
        print("OK " if got == hx else "BAD", got)

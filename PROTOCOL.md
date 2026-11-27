# Phonak LE control protocol (notes)

Decoded from an Android btsnoop capture of myPhonak (2026-11-27), aids `LE_H-/LE_V-Phonak hö`,
model 067-1500, LE firmware 1.0.9.0. Raw captures are not published (they contain personal data);
the replayed startup writes are in `app/Resources/init-*.txt`.

## Transport
Service `D099CD20-B2EA-11E5-BF01-0002A5D5C51B` (ATT handles as seen from the phone):

| handle | characteristic | props | role |
|---|---|---|---|
| 0x0004 | `388706A0-B2EB-11E5-A790-0002A5D5C51B` | notify | framed responses/events from aid (CCCD 0x0005) |
| 0x0007 | `2C1B1820-B2EB-11E5-8F66-0002A5D5C51B` | writeNoResp | phone writes `ff ff` once at start |
| 0x0009 | `2016EC20-B2EB-11E5-A307-0002A5D5C51B` | writeNoResp | framed commands to aid |
| 0x000b | `43802B40-B2EB-11E5-B6C5-0002A5D5C51B` | notify | 2-byte values (e.g. `b3 01`, `99 00`), purpose unknown (CCCD 0x000c) |
| 0x000e | `48FACB60-C0D9-11E5-B34C-0002A5D5C51B` | read | reads `00 70` |

Session start seen from the phone: enable notify on 0x0005 and 0x000c → write `00 00 03 04 01 00`
to 0x0009 (unframed) → write `ff ff` to 0x0007 → framed commands. No visible authentication.

## Framing
`[N] 0a 00 09 00 [plen] [payload] [crc32 LE]`. N = bytes following N. Aid events use `0a 00 09 08`.
CRC: CRC-32 poly 0x04C11DB7, MSB-first, init/xorout 0xFFFFFFFF, over `frame[3:-4]` as
little-endian 32-bit words zero-padded to a multiple of 4. Verified on all 278 captured frames.
Payload starts `[opcode][seq]`; responses use opcode+1 with the same seq and status `00`.

## Ambient / streaming mix
Command (sent to each aid with its own seq): `4e <seq> b5 00 01 <step> 01`
- step 0..10: 0 = all ambient, 5 = 50/50, 10 = all streamed media.
- Ack: `4f <seq> 00`. Then event `01 3d 00 <step> 70 00 <counter> 00`.

## Battery
Read parameter 0x00ae: `58 <seq> ae 00` → `59 <seq> 00 <percent>`. Inferred: only decreases over time
(R 39→35, L 46→41 over ~20 min); not yet checked against myPhonak.

## Pairing
Each aid's LE side must be bonded with the host (macOS shows a pairing prompt; the aid beeps).
Unbonded, the aid rejects setting 0x5d in the session-open frame with status 9 and refuses all
further requests with status 1.

Implementation: `tools/phonak_proto.py`, app in `app/`.

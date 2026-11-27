#!/usr/bin/env python3
"""Decode ATT (GATT) traffic from an Android btsnoop_hci.log.

Prints LE connections plus every ATT write / notification / read, with
timestamps, so slider moves in the myPhonak app can be lined up with the
bytes sent to the hearing aids. Also reconstructs the handle -> UUID map when
the log contains GATT discovery.

Usage: btsnoop_att.py btsnoop_hci.log [--all]
"""
import struct
import sys
from datetime import datetime, timedelta

EPOCH_DELTA = 0x00DCDDB30F2F8000  # microseconds from year 0 to 1970

ATT_OPS = {
    0x01: "ErrorRsp", 0x02: "MtuReq", 0x03: "MtuRsp", 0x04: "FindInfoReq", 0x05: "FindInfoRsp",
    0x08: "ReadByTypeReq", 0x09: "ReadByTypeRsp", 0x0A: "ReadReq", 0x0B: "ReadRsp",
    0x0C: "ReadBlobReq", 0x0D: "ReadBlobRsp", 0x10: "ReadByGroupReq", 0x11: "ReadByGroupRsp",
    0x12: "WriteReq", 0x13: "WriteRsp", 0x52: "WriteCmd", 0x1B: "Notify", 0x1D: "Indicate",
    0x1E: "Confirm",
}


def uuid_str(b):
    if len(b) == 2:
        return "%04X" % struct.unpack("<H", b)[0]
    h = b[::-1].hex().upper()
    return f"{h[0:8]}-{h[8:12]}-{h[12:16]}-{h[16:20]}-{h[20:]}"


def records(path):
    with open(path, "rb") as f:
        hdr = f.read(16)
        assert hdr[:8] == b"btsnoop\0", "not a btsnoop file"
        while True:
            rh = f.read(24)
            if len(rh) < 24:
                return
            olen, ilen, flags, drops, ts = struct.unpack(">IIIIq", rh)
            data = f.read(ilen)
            t = datetime(1970, 1, 1) + timedelta(microseconds=ts - EPOCH_DELTA)
            yield t, flags, data, olen


def main():
    path = sys.argv[1]
    show_all = "--all" in sys.argv
    conns = {}          # conn handle -> address
    frag = {}           # conn handle -> (direction, bytes, expected)
    handles = {}        # (addr, att handle) -> uuid
    pending_reads = {}  # conn handle -> att handle
    truncated = 0
    out = []

    for t, flags, data, olen in records(path):
        if len(data) < olen:
            truncated += 1
        sent = (flags & 1) == 0  # 0 = host->controller (phone sending)
        if not data:
            continue
        ptype, body = data[0], data[1:]
        if ptype == 0x04 and len(body) >= 3 and body[0] == 0x3E:  # LE meta event
            sub = body[2]
            if sub in (0x01, 0x0A) and body[3] == 0:
                h = struct.unpack("<H", body[4:6])[0] & 0x0FFF
                addr = ":".join("%02X" % x for x in body[8:14][::-1])
                conns[h] = addr
                out.append(f"{t:%H:%M:%S.%f}  LE connected handle=0x{h:03x} addr={addr}")
            continue
        if ptype == 0x04 and len(body) >= 6 and body[0] == 0x05:  # disconnect complete
            h = struct.unpack("<H", body[3:5])[0] & 0x0FFF
            if h in conns:
                out.append(f"{t:%H:%M:%S.%f}  disconnected handle=0x{h:03x} reason=0x{body[5]:02x}")
            continue
        if ptype != 0x02 or len(body) < 4:
            continue
        hf, alen = struct.unpack("<HH", body[:4])
        h, pb = hf & 0x0FFF, (hf >> 12) & 0x3
        payload = body[4:4 + alen]
        key = (h, sent)
        if pb == 0x01:  # continuation
            if key not in frag:
                continue
            buf, need = frag[key]
            buf += payload
            if len(buf) < need:
                frag[key] = (buf, need)
                continue
            del frag[key]
            l2 = buf
        else:
            if len(payload) < 4:
                continue
            need = struct.unpack("<H", payload[:2])[0] + 4
            if len(payload) < need:
                frag[key] = (payload, need)
                continue
            l2 = payload
        l2len, cid = struct.unpack("<HH", l2[:4])
        if cid != 0x0004:
            continue
        att = l2[4:4 + l2len]
        if not att:
            continue
        op = att[0]
        addr = conns.get(h, f"handle0x{h:03x}")
        who = "phone->aid" if sent else "aid->phone"

        # GATT discovery bookkeeping
        if op == 0x09 and len(att) > 2 and att[1] in (7, 21):  # characteristic declarations
            ln = att[1]
            for i in range(2, len(att) - ln + 1, ln):
                e = att[i:i + ln]
                vh = struct.unpack("<H", e[3:5])[0]
                handles[(addr, vh)] = uuid_str(e[5:])
                handles[(addr, vh + 1)] = uuid_str(e[5:]) + " (CCCD?)"
        if op == 0x11 and len(att) > 2:
            ln = att[1]
            for i in range(2, len(att) - ln + 1, ln):
                e = att[i:i + ln]
                s, en = struct.unpack("<HH", e[:4])
                out.append(f"          service 0x{s:04x}-0x{en:04x} {uuid_str(e[4:])} ({addr})")
        if op == 0x05 and len(att) > 2:
            fmt = 2 if att[1] == 1 else 16
            for i in range(2, len(att) - (2 + fmt) + 1, 2 + fmt):
                ah = struct.unpack("<H", att[i:i + 2])[0]
                u = uuid_str(att[i + 2:i + 2 + fmt])
                if u == "2902":
                    handles[(addr, ah)] = handles.get((addr, ah - 1), "?") + " CCCD"
        if op == 0x0A:
            pending_reads[h] = struct.unpack("<H", att[1:3])[0]

        if op in (0x12, 0x52, 0x1B, 0x1D) and len(att) >= 3:
            ah = struct.unpack("<H", att[1:3])[0]
            val = att[3:]
            name = handles.get((addr, ah), "")
            out.append(f"{t:%H:%M:%S.%f}  {addr}  {who:10s} {ATT_OPS[op]:9s} h=0x{ah:04x} {name}\n"
                       f"                 {val.hex(' ')}")
        elif op == 0x0B:
            ah = pending_reads.pop(h, None)
            out.append(f"{t:%H:%M:%S.%f}  {addr}  {who:10s} ReadRsp   h=0x{ah or 0:04x} "
                       f"{handles.get((addr, ah), '')}\n                 {att[1:].hex(' ')}")
        elif op == 0x01 and len(att) >= 5:
            out.append(f"{t:%H:%M:%S.%f}  {addr}  ErrorRsp req=0x{att[1]:02x} h=0x{struct.unpack('<H', att[2:4])[0]:04x} err=0x{att[4]:02x}")
        elif show_all:
            out.append(f"{t:%H:%M:%S.%f}  {addr}  {who:10s} {ATT_OPS.get(op, hex(op))} {att[1:].hex(' ')}")

    print("\n".join(out))
    print(f"\n# records with truncated payload: {truncated}")
    if handles:
        print("# discovered handles:")
        for (a, hh), u in sorted(handles.items()):
            print(f"#   {a} 0x{hh:04x} {u}")


if __name__ == "__main__":
    main()

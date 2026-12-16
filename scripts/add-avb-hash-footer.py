#!/usr/bin/env python3
"""Append an unsigned AVB hash footer (algorithm NONE) to an Android boot/recovery image.

Mirrors what TWRP's recovery.img carries: vbmeta with no signature, a hash descriptor
over the image payload, and an AVBf footer. Meizu/Qualcomm ABL accepts this on an
unlocked device when booting the recovery slot (it rejects images with no footer:
fastboot-reason:avb).
"""
import argparse, hashlib, os, struct, sys

BLOCK = 4096
FOOTER_SIZE = 64
VBMETA_SIZE = 512


def page_align(n: int) -> int:
    return (n + BLOCK - 1) // BLOCK * BLOCK


def content_end(d: bytes) -> int:
    """End offset of Android boot image v2 payload (header+kernel+ramdisk+dtbo+dtb), page aligned."""
    (ksz, kaddr, rsz, raddr, ssz, saddr, tags, page, hver, osv) = struct.unpack_from("<10I", d, 8)
    if d[:8] != b"ANDROID!":
        raise SystemExit("not an ANDROID! boot image")
    if hver != 2 or page not in (2048, 4096):
        raise SystemExit(f"unsupported header v{hver} page {page}")
    rdsz = struct.unpack_from("<I", d, 1632)[0]
    dsz = struct.unpack_from("<I", d, 1648)[0]
    return page + page_align(ksz) + page_align(rsz) + page_align(rdsz) + page_align(dsz)


def make_vbmeta(image: bytes, image_size: int, partition_name: str) -> bytes:
    salt = os.urandom(32)
    digest = hashlib.sha256(salt + image[:image_size]).digest()
    name = partition_name.encode()
    desc = struct.pack(">QQQ", 2, 192, image_size)          # tag, num_bytes_following, image_size
    desc += b"sha256".ljust(32, b"\0")
    desc += struct.pack(">IIII", len(name), len(salt), len(digest), 0)
    desc += b"\0" * 60                                        # reserved
    desc += name + salt + digest
    desc += b"\0" * (208 - len(desc))
    aux = b"\0" * 0 + desc                                   # hash/sig/pk all absent (algorithm NONE)
    aux = aux + b"\0" * (256 - len(aux))
    hdr = bytearray(256)
    struct.pack_into(">4s", hdr, 0, b"AVB0")
    struct.pack_into(">IIQQIQQQQQQQQQQQII", hdr, 4,
                     1, 0,           # required libavb version
                     0, 256,         # auth block, aux block
                     0,              # algorithm NONE
                     0, 0, 0, 0, 0, 0, 0, 0,   # hash, signature, pk, pkm = 0
                     0, 208,         # descriptors offset, size
                     0,              # rollback
                     0,              # flags
                     0)              # rollback location
    rel = b"avbtool 1.1.0"
    hdr[128:128 + len(rel)] = rel
    return bytes(hdr) + aux


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("input")
    ap.add_argument("output")
    ap.add_argument("--partition-name", default="recovery")
    ap.add_argument("--partition-size", type=lambda x: int(x, 0), default=64 * 1024 * 1024)
    a = ap.parse_args()

    d = open(a.input, "rb").read()
    orig = content_end(d)
    if orig > a.partition_size - VBMETA_SIZE - FOOTER_SIZE:
        raise SystemExit("image payload too large for partition size")
    img = bytearray(d[:orig].ljust(orig, b"\0"))
    vb = make_vbmeta(bytes(img), orig, a.partition_name)
    buf = bytearray(img) + vb
    buf += b"\0" * (a.partition_size - FOOTER_SIZE - len(buf))
    footer = struct.pack(">4sIIQQQ", b"AVBf", 1, 0, orig, orig, VBMETA_SIZE) + b"\0" * 28
    buf += footer
    assert len(buf) == a.partition_size
    open(a.output, "wb").write(buf)
    print(f"{a.output}: orig={orig} vbmeta@{orig} sha256={hashlib.sha256(buf).hexdigest()}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
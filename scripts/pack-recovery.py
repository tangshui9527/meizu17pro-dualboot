#!/usr/bin/env python3
"""Pack an Android boot header v2 recovery image for Meizu 17 Pro (m2091).

The stock m2091 recovery.img layout (parsed from backups/m2091-20261216-035727):
  header v2, page_size=4096, kernel_addr=0x8000, ramdisk_addr=0x1000000,
  tags_addr=0x100, dtb_addr=0x01f00000, header_size=1660, partition 64 MiB.

This script only writes a regular host file; it never touches a block device.
"""

import argparse
import hashlib
import struct
import sys

PAGE = 4096
HEADER_V2_SIZE = 1660
STOCK_CMDLINE = (
    "console=ttyMSM0,115200n8 earlycon=msm_geni_serial,0xa90000 "
    "androidboot.hardware=qcom androidboot.console=ttyMSM0 "
    "androidboot.memcg=1 lpm_levels.sleep_disabled=1 "
    "video=vfb:640x400,bpp=32,memsize=3072000 msm_rtb.filter=0x237 "
    "service_locator.enable=1 androidboot.usbcontroller=a600000.dwc3 "
    "swiotlb=2048 loop.max_part=7 cgroup.memory=nokmem,nosocket "
    "reboot=panic_warm buildvariant=user"
)


def align(n: int, page: int = PAGE) -> int:
    return (n + page - 1) // page * page


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--kernel", required=True, help="kernel payload (Image or Image.gz[-dtb])")
    ap.add_argument("--ramdisk", required=True, help="initramfs.cpio.gz")
    ap.add_argument("--dtb", required=True, help="sm8250-meizu-m2091.dtb")
    ap.add_argument("--recovery-dtbo", default="", help="optional recovery_dtbo blob (stock uses one)")
    ap.add_argument("--output", required=True)
    ap.add_argument("--pad-size", type=lambda x: int(x, 0), default=64 * 1024 * 1024)
    ap.add_argument("--os-version", type=lambda x: int(x, 0), default=0x1600016B)
    ap.add_argument("--append-cmdline", default="")
    ap.add_argument(
        "--cmdline-file", default="",
        help="raw 1536-byte cmdline area (512-byte cmdline + 1024-byte extra_cmdline) copied verbatim",
    )
    args = ap.parse_args()

    kernel = open(args.kernel, "rb").read()
    ramdisk = open(args.ramdisk, "rb").read()
    dtb = open(args.dtb, "rb").read()
    dtbo = open(args.recovery_dtbo, "rb").read() if args.recovery_dtbo else b""
    if not kernel or not ramdisk or not dtb:
        print("kernel, ramdisk and dtb must be non-empty", file=sys.stderr)
        return 2
    if dtb[:4] != b"\xd0\x0d\xfe\xed":
        print("warning: dtb does not start with FDT magic", file=sys.stderr)

    kernel_offset = PAGE
    ramdisk_offset = kernel_offset + align(len(kernel))
    dtbo_offset = ramdisk_offset + align(len(ramdisk)) if dtbo else 0
    dtb_offset = (dtbo_offset + align(len(dtbo))) if dtbo else (ramdisk_offset + align(len(ramdisk)))

    sha = hashlib.sha1()
    for blob in (kernel, ramdisk, dtbo, dtb):
        sha.update(blob)
    image_id = sha.digest() + b"\0" * (32 - len(sha.digest()))

    if args.cmdline_file:
        raw_cmd = open(args.cmdline_file, "rb").read()
        if len(raw_cmd) > 1536:
            print("cmdline file must be <= 1536 bytes", file=sys.stderr)
            return 2
        raw_cmd = raw_cmd + b"\0" * (1536 - len(raw_cmd))
        cmdline_buf = raw_cmd[:512]
        extra_cmdline_buf = raw_cmd[512:1536]
    else:
        cmdline = (STOCK_CMDLINE + args.append_cmdline).encode("ascii")
        if len(cmdline) >= 512:
            print("cmdline too long", file=sys.stderr)
            return 2
        cmdline_buf = cmdline + b"\0" * (512 - len(cmdline))
        extra_cmdline_buf = b"\0" * 1024

    header = bytearray()
    header += b"ANDROID!"
    header += struct.pack(
        "<8I",
        len(kernel), 0x00008000,
        len(ramdisk), 0x01000000,
        0, 0,
        0x00000100, PAGE,
    )
    header += struct.pack("<2I", 2, args.os_version)
    header += b"\0" * 16
    header += cmdline_buf
    header += image_id
    header += extra_cmdline_buf  # extra_cmdline
    header += struct.pack(
        "<IQI2I",
        len(dtbo), dtbo_offset, HEADER_V2_SIZE, len(dtb), 0x01F00000,
    )
    header += b"\0" * (HEADER_V2_SIZE - len(header))
    assert len(header) == HEADER_V2_SIZE

    out = bytearray(align(HEADER_V2_SIZE))
    out[:len(header)] = header
    out += b"\0" * (kernel_offset - len(out))
    out += kernel
    out += b"\0" * (ramdisk_offset - len(out))
    out += ramdisk
    if dtbo:
        out += b"\0" * (dtbo_offset - len(out))
        out += dtbo
    out += b"\0" * (dtb_offset - len(out))
    out += dtb
    if args.pad_size:
        if len(out) > args.pad_size:
            print(
                f"image too large: {len(out)} > pad size {args.pad_size}",
                file=sys.stderr,
            )
            return 1
        out += b"\0" * (args.pad_size - len(out))

    with open(args.output, "wb") as f:
        f.write(out)
    print(f"wrote {args.output}: {len(out)} bytes")
    print(
        f"  kernel={len(kernel)}@{kernel_offset:#x} ramdisk={len(ramdisk)}@{ramdisk_offset:#x} "
        f"dtbo={len(dtbo)}@{dtbo_offset:#x} dtb={len(dtb)}@{dtb_offset:#x}"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
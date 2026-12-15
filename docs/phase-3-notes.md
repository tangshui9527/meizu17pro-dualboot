# Phase 3 notes — confirmed m2091 fastboot facts

These facts were collected **read-only** with `fastboot getvar all` while the phone was in fastboot mode on 2026-12-16. No partition was flashed, erased, or modified.

## Confirmed hardware / bootloader state

- Product string reported by bootloader: `M1971` (normal Meizu 17 Pro bootloader quirk; community reports show the same for M091Q/M2091).
- Platform string: `kona` (SM8250), variant `SM8 UFS`.
- Bootloader lock state: `unlocked:yes` / `lock_state:unlocked`; `secure_state:secure`.
- `fastboot getvar all` listed **101 partitions and no `_a` / `_b` suffixed partitions** → this is **A-only single-slot**, not Android A/B.
- A dedicated `recovery` partition **does exist** → **Branch A is the real path**; Branch B (Recovery-as-Boot + kexec) is not needed for m2091.

## Key partition sizes from fastboot (sanitized)

| Partition | Size | Type | Role / note |
|---|---:|---|---|
| `boot` | 260.00 MiB | raw | Android boot image (single slot) |
| `recovery` | 64.00 MiB | raw | Dedicated recovery; candidate for mainline kernel + initramfs |
| `dtbo` | 24.00 MiB | raw | Vendor DTBO / panel & touch data source |
| `vbmeta` | 64 KiB | raw | AVB metadata |
| `vbmeta_system` | 64.00 MiB | raw | System AVB metadata |
| `misc` | 1.00 MiB | raw | BCB / boot control |
| `cache` | 512.00 MiB | ext4 | Non-userdata candidate; verify Android usage before repurposing |
| `metadata` | 16.00 MiB | ext4 | Encryption/metadata — do not touch |
| `custom` | 1.00 GiB | raw | Candidate extra space; verify role before use |
| `vm-system` | 128.00 MiB | raw | Existing vendor VM partition; inspect before reuse |
| `vm-linux` | 32.00 MiB | raw | Existing vendor VM partition; inspect before reuse |
| `super` | 5.30 GiB | raw | Dynamic Android `system`/`vendor`/`product` container — do not touch |
| `userdata` | 105.23 GiB | f2fs | **Strictly off-limits; never format or use for Linux rootfs** |
| `bootbak` / `dtbobak` / `vbmetabak` | 260 / 24 / 0.06 MiB | raw | Vendor backup copies; not primary boot targets |
| `persist` | 32.00 MiB | raw | Sensors/Wi-Fi/BT calibration — back up separately before risky experiments |

> `system`, `vendor`, `product` live inside `super` as dynamic logical partitions; they are not standalone by-name partitions on this device.

## Branch A plan (replaces the earlier A/B assumption)

1. Back up `boot`, `recovery`, `dtbo`, `vbmeta`, `vbmeta_system`, `misc` (plus `persist` as an extra safety copy) and verify SHA-256.
2. Build a m2091 mainline kernel + custom initramfs; package with `mkbootimg` into the `recovery` partition layout (64 MiB budget).
3. Early initramfs logic: clear `misc` BCB (`boot-recovery` field) before handing off, then mount the chosen non-encrypted rootfs store (verify `cache` / `custom` / `vm-system` actually free and unmounted first).
4. Normal boot: untouched `boot` + Android `super` + `userdata` → Flyme as before.
5. `Vol+ + Power` or `reboot recovery`: Bootloader enters `recovery` → mainline Linux.
6. `reboot` inside Linux: clear BCB and reboot back to Android.

## Inputs still required from Android userspace

The phone is currently in fastboot, so the Android-side probe could not run yet. After booting back into Flyme with wireless adb enabled, collect:

1. `ro.boot.slot_suffix` (expected empty) and `/proc/cmdline`.
2. `/dev/block/by-name` and `/dev/block/mapper` map + free space of `cache` / candidate rootfs partitions.
3. Panel name / DSI properties, touch controller I2C/SPI address, IRQ/reset GPIO hints from DT and input devices.
4. `persist` backup decision and root availability (`su`).

## Hard constraints

- Never format, resize, mount read-write, or otherwise touch `userdata`.
- Never flash `boot`/`recovery` without a verified backup copied offline.
- Keep BCB cleanup / routing logic idempotent and fail-safe back to Android.
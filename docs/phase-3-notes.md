# Phase 3 notes (do not build flashable images yet)

This file records the decision points that depend on the real probe output from `scripts/m2091_probe.sh`.

## Branch selection gate

- **Branch A candidate:** at least one of `recovery`, `recovery_a`, `recovery_b` exists in `/dev/block/by-name`.
  - Plan: `mkbootimg` package mainline `Image.gz-dtb` + custom initramfs into the recovery slot(s).
  - Initramfs early logic: detect dedicated Linux entry signal, clear `misc` BCB (`boot-recovery` field) before handing off, mount an unused non-encrypted partition (candidate: inactive `system_b` after verifying it is not required by Android), or fall back to `tmpfs`.
- **Branch B candidate:** no dedicated recovery partition, but `boot_a` and `boot_b` exist (Recovery-as-Boot / ramdisk routing).
  - Plan: modify the active `boot` ramdisk early init, read `/dev/input/event*` for `KEY_VOLUMEUP`, and if held, `kexec` into a mainline Linux kernel stored in an inactive slot.
  - Risk: modifying `boot` requires a verified restore path; keep the Phase 2 backup offline first.
- **Branch C (unexpected):** neither pattern matches. Stop and reassess from the raw partition table and `/proc/cmdline`.

## Inputs still required from the device

1. Active slot suffix and inactive slot suffix.
2. Full by-name table, including whether `recovery*` exists and whether `system_b` / `vendor_b` / `product_b` are real by-name entries or only dynamic `mapper` entries.
3. Free space and current mount state of `cache` and candidate slots.
4. Panel and touch controller identity (DT compatible / panel name / input name / driver).
5. `misc` backup and boot-chain backups verified with SHA-256.

## Hard constraints

- Never format, resize, mount read-write, or otherwise touch `userdata`.
- Never flash a boot/recovery image without a verified Phase 2 backup on offline storage.
- Keep BCB cleanup or routing logic idempotent and fail-safe back to Android.
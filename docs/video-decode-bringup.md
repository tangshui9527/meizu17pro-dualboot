# m2091 (Meizu 17 Pro, SM8250) hardware video decode bring-up (iris / Venus, VPU20 p4)

Status: **working** — H.264 → NV12 hardware decode on `/dev/video0` via mainline
`qcom-iris` (HFI gen1, firmware `qcom/vpu/vpu20_p4.mbn`), 88 frames decoded from a
640x360 High profile test clip, no SMMU faults.

## Root causes found and fixed

1. **VPU firmware physical load address (TZ / PAS ID 9)**
   TZ rejects `qcom_mdt_load` into the DT `video_mem` window. It only accepts the
   firmware region at **0x89b00000, size 0x500000**. Patch
   `0007-qcom-iris-m2091-vpu-bringup.patch` forces `res.start/res.end` in
   `iris_load_fw_to_memory()`. Proper fix later: move `video_mem` in DT (overlaps
   `slpi_mem` 0x88c00000+0x1500000) and reflash dtb.

2. **`-40 ELOOP` when loading split firmware (b00..b10) from `open("/dev/video0")`**
   `iris_core_init()` was running inside `iris_open()`, i.e. inside a `do_file_open()`
   syscall whose `nameidata` is still active (`current->nameidata`). Nested
   `request_firmware()` opens tens of files; each path walk goes through the
   `/lib -> usr/lib` symlink, incrementing the inherited `total_link_count`.
   After 40 links (`MAXSYMLINKS`) every further lookup returns `-ELOOP` (-40).
   Fix: initialize the core once at **probe time** (module load / udev context, no
   outer nameidata) instead of first `open()`:
   `pm_runtime_resume_and_get()` -> `iris_core_init()` -> `pm_runtime_put_sync()`
   at the end of `iris_probe()`. Runtime PM must be resumed *before* core init,
   otherwise the HFI queues init triggers a nested resume and times out (-110).

3. **"Decode returns an empty LAST frame then EPIPE" is not a bug**
   The first SPS/PPS makes the firmware send `HFI_MSG_EVENT_NOTIFY`
   (`HFI_EVENT_SESSION_SEQUENCE_CHANGED`, 9 changed properties incl. 640x368) and
   flush all capture buffers: the driver sets the dynamic-resolution-change (DRC)
   state and returns one capture buffer flagged `V4L2_BUF_FLAG_LAST` with
   `bytesused=0`. A stateful decoder client must handle this (GStreamer/v4l2-ctl do):
   `VIDIOC_SUBSCRIBE_EVENT(V4L2_EVENT_SOURCE_CHANGE)`, then on the LAST buffer:
   `STREAMOFF(CAP)` -> `REQBUFS(CAP,0)` -> `G_FMT(CAP)` -> `REQBUFS`/`QBUF` ->
   `STREAMON(CAP)` and re-feed the bitstream. `/var/tmp/v4l2dec.c` was updated to
   do this and then decoded 88 frames (NV12 640x384, 368640 bytes each, I/P/B
   pattern visible in flags).

## Deployed artifacts

- Module installed at
  `/usr/lib/modules/7.3.8-dirty/kernel/drivers/media/platform/qcom/iris/qcom-iris.ko`
  (md5 `4ed7ec19112870eab0bb48eb938a53ac`), autoloads on boot via udev.
- Test client `/var/tmp/v4l2dec` (`/var/tmp/v4l2dec.c`), clip
  `/var/tmp/h264test.264` (640x360 High, 99889 B, 1 s).
- Depends on patched `mdt_loader.ko` (repaired each boot by initramfs).
- Removed the old blacklist (`/etc/modprobe.d/blacklist-qcom-iris.conf` ->
  `.disabled`), which was added back when firmware was missing; udev now
  autoloads the module on device add again (verified via `udevadm trigger`).
- Verified on a fresh boot (2026-12-20 04:03): `modprobe qcom_iris` ->
  `/dev/video0` decode runs 88 frames with no SMMU faults.
- TODO: dtb `video_mem` move to 0x89b00000+0x500000 (and slpi_mem shrink),
  crash-log analysis report, encoder (`/dev/video1`) smoke test.

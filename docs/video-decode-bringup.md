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

4. **EOS / drain on VPU20 p4 firmware (session error 0x1004)**
   `V4L2_DEC_CMD_STOP` (used by GStreamer's stateful decoder on EOS) calls
   `iris_hfi_gen1_session_drain()`, which sent an empty `HFI_CMD_SESSION_EMPTY_BUFFER`
   with `packet_buffer = 0xdeadb000`. SM8250 firmware (VPU20 p4, <= 1.0.87) answers
   `SESSION_ERROR` `0x1004` and the driver ends up wedged (interrupt thread stuck,
   rmmod hangs, needs a hard reboot). Same quirk is documented in the Venus driver
   (`vdec.c`: IS_IRIS2 + fw <= 1.0.87 -> NULL EOS addr). Fix: send
   `packet_buffer = 0` for drain and ignore ETB_DONE with zero packet_buffer.

## Testing hardware decode (GStreamer)

Packages on the phone: `gstreamer1.0-tools gstreamer1.0-plugins-base
gstreamer1.0-plugins-good gstreamer1.0-plugins-bad gstreamer1.0-x scrot`.

- Headless decode check (all 30 frames, ~20 ms, clean EOS):
  `gst-launch-1.0 -e filesrc location=/var/tmp/h264test.264 ! h264parse ! v4l2h264dec ! video/x-raw,format=NV12 ! fakesink sync=false`
- Visible playback on the XFCE desktop (display :99, visible through RustDesk):
  `DISPLAY=:99 gst-launch-1.0 filesrc location=/var/tmp/h264loop.264 ! h264parse ! v4l2h264dec ! videoconvert ! ximagesink sync=true`
  (`h264loop.264` = h264test.264 concatenated 60 times = 60 s loop, 5.99 MB).
- Note: RustDesk/remote desktop does NOT use the phone VPU; the VPU decode is done
  by `v4l2h264dec` on `/dev/video0`, RustDesk only mirrors the XFCE window.
- `qcom-iris ... error in ftb done` in dmesg at teardown is cosmetic (drain EOS
  completion for an already-released tag); pipeline still prints EOS normally.
- Screenshot: `docs/hwdec-xfce-screenshot.png`.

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

## 2026-12-23 复验（当前镜像）

- 重新安装用户态工具：`gstreamer1.0-tools gstreamer1.0-plugins-base
  gstreamer1.0-plugins-good gstreamer1.0-plugins-bad v4l-utils`（`--no-install-recommends`）。
- 用 ffmpeg 重新生成 640x360 High profile / 1 s 测试片 `/var/tmp/h264test.264`（98 KB），
  运行：`gst-launch-1.0 -e filesrc location=/var/tmp/h264test.264 ! h264parse ! v4l2h264dec !
  video/x-raw,format=NV12 ! fakesink sync=false`。
- 结果：约 34 ms 干净 EOS，`/dev/video0`（qcom-iris-decoder）完成硬解，dmesg 仅 1 条已知 cosmetic
  `qcom-iris ... error in ftb done`，0 条 SMMU fault。当前 XFCE 真实屏为 `:98`，可见播放把文档里的
  `:99` 换成 `:98`。
- VA-API：Debian trixie arm64 的 Mesa 不提供 `msm_drv_video.so`，`vainfo` 无法初始化；本机实际可用路径是
  **V4L2 stateful（qcom-iris / v4l2h264dec）**，不是 VA-API。浏览器若走 V4L2 可硬解，走 VA-API 则不会。

# Adreno 650 (a650) 主线 GPU bring-up 记录 — m2091 / SM8250 / Linux 7.3.8

状态：**已跑通，Xorg glamor GPU 加速成功**（2026-12-23 实测；内核 zap 动态 DMA 修复）

## 结论

1. **硬挂死元凶 = `REG_A6XX_RBBM_SECVID_TRUST_CNTL` 写入**。
   DTB 里 `&gpu_zap_shader { status = "disabled"; }` → `a6xx_zap_shader_init()` 返回 `-ENODEV` →
   `a6xx_gpu.c` ENODEV 回退分支写 `SECVID_TRUST_CNTL = 0` → m2091 上直接 TZ/XPU 锁死整机。
   - 补丁：`patches/0003-a6xx-skip-secvid-trust-cntl.patch`（experiment A：跳过该写，`ret = 0`）。
   - `modprobe msm separate_gpu_kms=1` 后 `/dev/dri/{card0,renderD128}` 出现，open 不再挂。
2. **固件**（`/lib/firmware/qcom/`）：`a650_gmu.bin`（GMU 日志 `Loaded GMU firmware v2.1.8`）、
   `a650_sqe.fw` v95（必须 ≥95）。`a650_zap.mdt/.b00/.b01/.b02` 保留但 zap-shader 节点已 disabled。
3. **提交真能跑完**：`scripts/gputest.c`（freestanding aarch64 raw ioctl 冒烟测试，见下）→
   `MSM_GEM_SUBMIT r=0`，`MSM_WAIT_FENCE r=0`，`MSM_PARAM_FAULTS=0`，
   debugfs `/sys/kernel/debug/dri/0/gpu` 中 ringbuffer `rptr == wptr`、`retired-fence == last-fence`，无 hangcheck。

## 踩坑记录

### WAIT_FENCE 超时参数是“绝对 ktime 截止时间”，不是相对时长
v7.3.8 `msm_drv.h: timeout_to_jiffies()` 拿传入的 `drm_msm_timespec` 与 `ktime_get()` 比较（`ktime_compare(*timeout, now) <= 0 → 0 jiffies`）。
传 `{tv_sec=5, tv_nsec=0}` 被当成 1970 年的截止点 → `dma_fence_wait_timeout(...,0)` 立刻返回 0 → 用户态收到 `-ETIMEDOUT (-110)`。
**修正**：`clock_gettime(CLOCK_MONOTONIC)` 取当前时间 + 5 s 再传（gputest.c 已这么做）→ `r=0` 且毫秒级返回。

### PM4 包头必须带奇偶校验位
`PKT7(opcode, cnt) = 0x70000000 | cnt | PM4_PARITY(cnt)<<15 | (opcode&0x7F)<<16 | PM4_PARITY(opcode)<<23`
（`PM4_PARITY` 见 `drivers/gpu/drm/msm/adreno/adreno_gpu.h`）。
之前手拼 `0x70000000`/`0x70100000` 缺 parity → CP `opcode error | possible opcode=0x70000000` → ring fault + hangcheck recover。
合法示例：`CP_SET_MARKER(0x65) cnt=1, payload 0x101` → `0x70E50001 0x00000101`。
另：`CP_THREAD_CONTROL` / `CP_SET_MARKER` 的完整 preamble 只出现在 `a7xx_submit()`；a650 走 `a6xx_submit()`。

## 开机自启（`/etc/rc.local` + `/usr/local/sbin/`，仓库 `scripts/boot/`）

- `wdfeed.sh`：喂 `/dev/watchdog0`（qcom_wdt，30 s bite）。CPU 硬挂时进程不 close → 30 s 后自动复位；`MAGICCLOSE=0`，正常 close 不会咬。
- `wifi-up.sh`：modprobe pwrseq-qcom-wcn / pci-pwrctrl-pwrseq / phy-qcom-qmp-pcie → ath11k_pci →
  MAC `90:f0:52:a9:5e:af` → **`iw dev wlp1s0 set power_save off`** → wpa_supplicant(/etc/wpa-yyds.conf) → dhclient。
  - 不开 power_save off 时延迟 700–1000 ms 且会被 AP deauth（Reason 6），SSH 卡死；关掉后 ping 3–5 ms。
- `rc.local`：mount debugfs → modprobe qcom_wdt + 起喂狗 → 后台 wifi-up.sh → `modprobe msm separate_gpu_kms=1`。
- 注意：`/usr` 是 `/dev/sda24` 的 f2fs，写完脚本要 `sync`，否则 watchdog 硬复位会丢未落盘写入。

## 网络入口

- 局域网：`ssh root@192.168.31.17`（密码见设备，`wlp1s0` DHCP）
- USB gadget：`ssh root@172.16.42.1`（172.16.42.2/24）

## XFCE 桌面 GPU 加速（2026-12-18 验证）

- `xf86-video-modesetting` 接 `card1`（`msm_dpu`）：`Option "kmsdev" "/dev/dri/card1"`、`Option "AccelMethod" "glamor"`。
- Xorg 需要打开 `/dev/tty0`；以 `tang` 启动会 `parse_vt_settings: Cannot open /dev/tty0 (Permission denied)`，因此 `vdisplay.service` 改为 root 启动 Xorg（`-nolisten tcp -ac`），再用 `runuser -u tang` 拉起 XFCE，音频/桌面进程仍属 tang。
- `DISPLAY=:99 glxinfo -B` 实测：`OpenGL renderer string: FD650`、`Accelerated: yes`；`xrandr` 为 DSI-1 `1080x2340`。
- 配置：`configs/xorg-m2091-gpu.conf`、`scripts/boot/start-vdisplay`、`scripts/systemd/vdisplay.service`；原 dummy 配置备份在手机 `/etc/X11/xorg.conf.d/10-headless.conf.dummy.bak`。
- 验证命令：`DISPLAY=:99 glxinfo -B`、`DISPLAY=:99 xrandr`、`systemctl is-active vdisplay rd-server`。

## 2026-12-23 复测：glamor 仍不稳定（已回退 AccelMethod=none）

- 单 DRM 卡（`separate_gpu_kms=0`）+ `AccelMethod=glamor` 下，普通 GL 应用在 800x600 及以上会稳定触发
  `adreno: UCHE | Out of bounds access` + `gpu fault ring 0 ... status 00800005` + `hangcheck recover`，
  最终导致 Xorg 画面花屏/面板错位；环境变量 `FD_MESA_DEBUG=nobin` 或 `sysmem` 只能避免纯 offscreen GL
  fault，Xorg glamor 自身画 `xmessage` 仍会触发 UCHE OOB（`AccelMethod=none` 下无 fault）。
- 已临时升级 Mesa `26.1.6-1~bpo13+1`（trixie-backports）复测，默认路径仍复现同样的 UCHE OOB，
  随后已降级回 trixie 的 `25.0.7-2+deb13u1` 并移除 backports 源。
- 当前正常配置：`/etc/modprobe.d/msm.conf` → `separate_gpu_kms=0`，`/usr/local/bin/start-vdisplay` →
  `accel=none`，`/etc/environment` 不设置 `FD_MESA_DEBUG`。桌面/截图/XFCE 面板正常。
- 结论：Adreno 650 简单 ioctl/GLES 冒烟可用，但 Xorg glamor 仍需从内核 a6xx GMEM/binning 或 Mesa
  freedreno 上游继续定位，暂不作为默认桌面加速。备份：`/root/backup-combined-20261223/start-vdisplay.none-final`。

## 2026-12-23 最终突破：zap shader 动态 DMA 加载成功，glamor 已稳定启用

根因确认：之前 `AccelMethod=none` 不是 glamor/Mesa 本身的问题，而是 **Adreno 650 从未退出 secure mode**（zap-shader DT 节点被禁 + 跳过 SECVID 写）：KMS scanout 和 `glReadPixels` 全为 0，复杂绘制读普通内存触发 `UCHE Out of bounds access`。

修复（参考同为 SM8250 的 `sitsirK/r8q-arch`）：
- DTS 启用 `&gpu_zap_shader`；
- `patches/0010-m2091-gpu-zap-dynamic-dma.patch`：`dma_alloc_coherent()` 动态分配 zap 区，把 **DMA handle（真实物理地址 `0xa28bd000` 这类 DRAM 地址）** 传给 `qcom_mdt_load`/PAS（不能传 `virt_to_phys(mem_region)` 的内核线性映射地址，TZ 会返回 -22）；认证失败时打印 warn 并继续，避免启动失败；
- 使用本机原厂签名固件 `/lib/firmware/qcom/a650_zap.{mdt,b00,b01,b02}`（与 Flyme vendor 一致）；
- 注意模块 vermagic 必须匹配 `7.3.8-dirty`（fast CI 需显式传 `KERNELRELEASE=7.3.8-dirty`）。

2026-12-23 实测结果：
- dmesg：`m2091: zap region dma=0x00000000a2804000 phys=0x00000000a2804000 (4096 bytes)`，**没有** `Unable to authorize` / `auth failed (-22)`（说明 PAS 认证通过）；
- `/tmp/glr`（EGL surfaceless pbuffer+FBO）：`FD650 | OpenGL ES 3.2 Mesa 25.0.7-2+deb13u1`，clear-red read=`255,0,0,255`，fbo-green read=`0,255,0,255`；
- Xorg `:98`：`AccelMethod glamor`，`DISPLAY=:98 glxinfo -B` → `Vendor: freedreno (0x5143)`, `Device: FD650`, `Accelerated: yes`, `direct rendering: Yes`；
- `glxgears -info` 使用 `FD650 / freedreno`，运行 `glxgears` + `xmessage` 后 **0 UCHE / 0 fault / 无 hangcheck**；
- 直接抓 KMS scanout fb（`/tmp/kmscap /dev/dri/card0`）全屏非 0，旋转后画面完整正常（XFCE 面板/图标/xmessage 窗口无花屏）；
- 已部署并持久化：`/usr/local/bin/start-vdisplay` → `accel=glamor`；`/usr/local/sbin/m2091-gpu-up.sh` 增加 renderD128 字符设备兜底创建；`/etc/X11/xorg-real.conf` → `glamor`（备份在 `/root/backup-combined-20261223/`）。
- 同时修复了重打 recovery 时误用旧 initramfs 导致的根分区只读问题：正确 ramdisk 取自 `out/debian-recovery-opt1-avb.img`（1,876,482 字节），新 recovery `out/debian-recovery-zap2-avb.img`（sha256 `7b603cc6...`）。

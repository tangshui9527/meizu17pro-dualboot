# m2091 Debian 健壮性审计与修复（2026-12-20）

## 已修复并验证

1. **`m2091-bcb-debian.service` 开机竞态**
   - `scripts/boot/m2091-bcb-debian.sh` 增加最多 15 秒等待 `/dev/disk/by-partlabel/misc` 或 `/dev/block/by-name/misc`。
   - 重新启动 unit 后为 active，BCB 校验为 `boot-recovery`。

2. **开机时间停在 1970**
   - 旧 `fake-hwclock-load.service` 运行早于 `rtc-pm8xxx` 探测，会被 RTC 覆盖。
   - 新建 `scripts/systemd/m2091-fakeclock-load.service`：`After=local-fs.target`、`Before=multi-user.target display-manager.service vdisplay.service`；已禁用旧 unit。
   - 旧 unit 的 `fake-hwclock-load` 必须 disabled（`systemctl disable fake-hwclock-load.service`）。

3. **休眠路径屏蔽**
   - `sleep.target`、`suspend.target`、`hibernate.target`、`hybrid-sleep.target` 全部 masked；`logind` 已设 `IdleAction=ignore`、`HandlePowerKey=ignore`、`HandleSuspendKey=ignore`、`HandleHibernateKey=ignore`。
   - 满足“SSH 随时在线，不需要 suspend”的要求。

4. **`/tmp` 挂载**
   - `/etc/fstab`：`tmpfs /tmp tmpfs rw,nosuid,nodev,size=512M 0 0`；当前已 remount 为 512M。下次启动后核对 `/proc/mounts`。

5. **systemd 配置噪声**
   - 自定义 `m2091-*.service` 权限改为 644，消除 `world-inaccessible`。
   - `m2091-waydroid-guard.service`：`KillMode=none` → `KillMode=mixed`。
   - root 用户管理器下用 `/dev/null` 屏蔽 PipeWire/WirePlumber/PulseAudio 单元，消除 root SSH 的依赖失败日志。
   - 创建缺失的 `/usr/share/doc/sysv-rc/init.d-README` 目标，消除 `/etc/init.d/README` 断链的 `stat() failed`。

6. **音频 ACP 探测导致的 q6asm/q6adm 开机报错**
   - 现象：每次启动约 60 次 `q6asm_dai_prepare: stream reg failed -22`、`q6adm Failed to close copp -22`，仅发生在 PipeWire 探测 ALSA 设备阶段，外放/麦克风之后正常。
   - 修复：`configs/wireplumber/51-meizu-audio.conf` 在 ALSA monitor 层直接禁用整张 `alsa_card.platform-sound`，不再让 ACP 逐个打开 MultiMedia1/2/3。
   - 输出/输入改由显式 adapter 提供：
     - `configs/pipewire/50-meizu-spk.conf` → `meizu-spk`（`pcm.meizu_spk`，2ch S16_LE 48000）
     - `configs/pipewire/50-meizu-mic.conf` → `meizu-mic`（`hw:0,0` capture）
   - 验证：重启 PipeWire/WirePlumber 后 `q6asm_dai_prepare` 计数保持 60→60（无新增），`meizu-spk` / `meizu-mic` 存在且为默认设备；零音量试播正常。

7. **XFCE 通知服务失败与重复进程**
   - `xfce4-notifyd` 用户 unit 的 drop-in 原先写死 `DISPLAY=:0`，实际虚拟显示是 `:99`，导致 unit failed，XFCE 自启动又另起一个进程。
   - 修复：`configs/systemd/user/xfce4-notifyd.service.d/override.conf` 改为 `Environment=DISPLAY=:99`；重启 unit 后 active，`systemctl --user --failed` 为 0。

## 仍未处理（需要内核/设备树改动或后续单独讨论）

- **Xorg 桌面 GPU 加速**：当前 Xorg `:99` 使用 `10-headless.conf` 的 dummy 驱动，`xrandr` 为 `DUMMY0 1920x1080`，`glxinfo -B` 为 `llvmpipe`、`Accelerated: no`；Adreno 650 的 `/dev/dri/card0`、`renderD128` 与 `msm` 驱动正常。隔离测试 `Xorg :98 -configdir /tmp/xorg-gpu-test`（使用现有 `configs/xorg-m2091-gpu.conf`）确认 modesetting + glamor 仍可用：`DSI-1 1080x2340`、`OpenGL renderer string: FD650`、`Accelerated: yes`。当前保留 dummy 的原因见 `rustdesk.service.d/20-force-cpu-drm.conf` 与 `m2091-screen-off.service`（物理屏背光关闭、RustDesk 隐藏 renderD128 走 CPU 抓帧）；切换前需验证 RustDesk 在真实 DSI KMS 桌面上的抓帧和重连。
- **msm DSI PLL 启动 WARN**：`DSI PLL(0) lock failed` 后触发 `clk_core_disable/unprepare` WARN，调用栈来自 `dsi_phy_driver_probe`；显示当前可用，需要内核/DT 修复。
- **`qcom-pon` 重复节点**：`can't register reboot mode -EEXIST`，两个 PMIC pon 节点重名；需要 DT/驱动修复。
- **根分区剩余空间**：`/` 仅剩约 277M，按用户要求单独讨论，不在本轮处理。
- **安全类问题**：按用户要求本轮不展开。
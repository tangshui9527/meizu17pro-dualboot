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

## OpenCode 体检后续（2026-12-20 中午）

原始报告：`docs/opencode-health-report-20261220.md`（免费模型 `opencode/big-pickle`，只读检查）。主 Agent 复核后处理如下：

### 已修复的小问题

1. **用户配置目录属主**
   - `/home/tang/.config/{systemd,systemd/user,pipewire,wireplumber}` 原为 `root:root`；递归修正为 `tang:tang`。子文件原本已是 `tang:tang`，不涉及内容变更。

2. **root SSH 用户管理器的音频依赖失败噪声**
   - 体检报告看到 `filter-chain` / `wireplumber` 依赖失败；复核确认这些是 root SSH 会话拉起 `user@0.service` 时，全局启用的 PipeWire 单元遇上 `ConditionUser=!root` 导致的。
   - `/root/.config/systemd/user/` 下已用指向 `/dev/null` 的软链屏蔽 pipewire/wireplumber/filter-chain/pulseaudio 等 8 个用户单元；12:02:35 之后不再出现失败。配置模板已纳入 `configs/systemd/root-user/`。

3. **ALSA 混音器初始化与麦克风路由存在启动竞态**
   - `m2091-audio-init.service` 与 `m2091-mic-route.service` 并行启动，前者会把 `PRI_MI2S_RX Audio Mixer MultiMedia1` 重新打开，和后者“MultiMedia1 关闭 / MultiMedia2 播放”的目标状态冲突。
   - `m2091-mic-route.service` 增加 `After/Wants=m2091-audio-init.service`；两个脚本加入可见日志，mic-route 在 `VA DMIC MUX0` 等待超时后明确报错退出。审计脚本补入仓库。

4. **irqwatch 误报 PEERSTALL 与日志暴涨**
   - 本机只运行 `m2091-irqwatch@0/@1`，但 `hb_thread` 把 CPU2–7 缺失的心跳文件当成 `age=9999`，从 11:56 起每 10 秒误报 PEERSTALL 并转储栈/中断，导致 `/var/tmp/m2091-irqwatch-local.log` 增长到 34M、`/dev/shm/m2091-peer-*` 累积 1100+ 个锁文件。
   - 修复：缺失心跳文件直接忽略；超时阈值 0.8s → 3s；同一目标报告限频 30s；启动时清理旧的 peer 锁文件；本地日志超过 32M 自动轮转为 `.1`。已重启 `irqwatch@0/@1` 验证不再新增误报。

5. **旧调试镜像清理**
   - 删除 `/var/tmp/adsp-nomap-avb.img`、`/var/tmp/debian-recovery-mic-avb.img`（各 64M，未挂载、无脚本引用，释放 128M）。旧 irqwatch 日志压缩归档后清空。

6. **`/var/tmp` 日志轮转**
   - irqwatch 本地日志现在超过 32M 自动轮转；旧文件保留为 `m2091-irqwatch-local.log.1`。

### 体检报告中经复核的误报/观察项

- **`heartbeat-before-*.log` 内容重复**：不是重复写入。`heartbeat.log` 是跨启动累积文件，unclean boot 时整份复制；因此各文件开头相同、尾部不同，属于预期行为。
- **`pactl info` Connection refused**：OpenCode 以 root 直接运行，没有 `XDG_RUNTIME_DIR=/run/user/1000`；tang 会话下默认 sink/source 仍为 `meizu-spk` / `meizu-mic`，音频链路正常。
- **`q6asm/q6adm` 报错**：均为 11:40 开机早期历史日志（修复前 60 条），之后无新增；12:08 的 DBGADM 只是调试打印。
- **历史 76 条 unclean**：记录的是“上一条启动的结束状态”，且 12/19–12/20 为高频桌面/音频调试期，包含大量人工强制重启；当前 boot 本身稳定，不能由该计数推断持续卡死。
- **12:12:48 UFS 错误恢复**：本次 boot 唯一一次 `pa_err/dl_err`（`saved_err=0x4`、`saved_uic_err=0x40`），host reset 后恢复 `HBA state operational`；`m2091-ufs-pm.service` 已生效（`rpm_lvl=0`、`spm_lvl=0`、`power/control=on`、SCSI LUN `power/control=on`），此前最近 12 个 journal boot 均为 0 次 UFS 错误。暂作为单次链路波动持续观察，不改内核/驱动。

## 仍未处理（需要内核/设备树改动或后续单独讨论）

- **Xorg 桌面 GPU 加速**：当前 Xorg `:99` 使用 `10-headless.conf` 的 dummy 驱动，`xrandr` 为 `DUMMY0 1920x1080`，`glxinfo -B` 为 `llvmpipe`、`Accelerated: no`；Adreno 650 的 `/dev/dri/card0`、`renderD128` 与 `msm` 驱动正常。隔离测试 `Xorg :98 -configdir /tmp/xorg-gpu-test`（使用现有 `configs/xorg-m2091-gpu.conf`）确认 modesetting + glamor 仍可用：`DSI-1 1080x2340`、`OpenGL renderer string: FD650`、`Accelerated: yes`。当前保留 dummy 的原因见 `rustdesk.service.d/20-force-cpu-drm.conf` 与 `m2091-screen-off.service`（物理屏背光关闭、RustDesk 隐藏 renderD128 走 CPU 抓帧）；切换前需验证 RustDesk 在真实 DSI KMS 桌面上的抓帧和重连。
- **msm DSI PLL 启动 WARN**：`DSI PLL(0) lock failed` 后触发 `clk_core_disable/unprepare` WARN，调用栈来自 `dsi_phy_driver_probe`；显示当前可用，需要内核/DT 修复。
- **`qcom-pon` 重复节点**：`can't register reboot mode -EEXIST`，两个 PMIC pon 节点重名；需要 DT/驱动修复。
- **根分区剩余空间**：`/` 仅剩约 277M，按用户要求单独讨论，不在本轮处理。
- **安全类问题**：按用户要求本轮不展开。
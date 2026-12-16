# 魅族 17 Pro 主线 Linux 双系统 — 交接文档

> 日期：2026-12-16 晚（约 19:00）  位置：广东罗定（设备均在本地局域网）
> 唯一目标：m2091（SM8250 kona）主线 Linux 7.3.8 + Flyme 双系统，不触碰 `userdata`、不格式化 `custom`。
> **路线已定**：kexec 正式放弃，改为「boot 分区镜像按需 dd 切换」；默认进 Debian；recovery 永久留给第三方 TWRP 当救援通道。

---

## 1. 当前状态（截至 19:00）

| 项 | 状态 |
|---|---|
| 手机所处模式 | **TWRP recovery 中**（18:51 用 `fastboot reboot recovery` 进入；`adb devices` 显示 `... recovery`） |
| boot 分区 | `Mu-alioth-0.img`（SM8250 参考 UEFI 试验镜像，**未验证**；仅按电源键会启动它） |
| dtbo 分区 | `out/sym-dtbo-proper.img`（主线符号版） |
| recovery 分区 | 第三方 TWRP（`downloads/twrp-meizu17pro/extracted/recovery.img`，md5 `9aec1b2e`）——救援通道，已验证可用 |
| 已构建未上机 | `/tmp/mainline-boot11.img`（纯 Debian 单一路由 initramfs，md5 `e74949809864eead07a8d7ac4827c5f8`） |
| 双端切换脚本 | `scripts/to-linux.sh`、`scripts/to-flyme.sh`（已 commit+push 2822e62，**未推到手机**） |
| `/custom` 现状 | 已有 `linux-rootfs.img`、`Image.gz-dtb`、`initramfs.cpio.gz`、`flyme/`（flyme-kernel.gz / flyme-ramdisk.cpio.gz / flyme-dtb / flyme-cmdline.txt）；**还没有** stock-boot.img / stock-dtbo.img / mainline-boot.img / mainline-dtbo.img / to-linux.sh |
| 原厂备份 | `backups/m2091-20261216-035727/`（boot.img、dtbo.img、recovery.img、misc.img、persist.img、vbmeta*.img、SHA256SUMS） |

**下一步第一件事**：在 TWRP 里用 adb 把切换所需 4 个镜像 + 脚本推进 `/custom`（TWRP adb 可直接 pull/push，大文件不再走 telnet/ACM/串口）。

---

## 2. 已验证的关键结论（累计）

1. **TLMM TrustZone panic 已修复**（commit `cce3631`，SCM 代理读 `qcom_scm_io_readl` 替代裸读 GPIO 方向寄存器）。boot6 pstore：全程无 SError，UFS 完整 probe 成功。
2. **UFS 挂死根因已修复**（commit `3bf10e6`）：4 个 `regulator-fixed` min≠max 导致 `-EINVAL` → UFS/USB PHY supplier 永远 defer → 黑屏挂死。已改 min=max。
3. **ABL/DTBO 规则**：boot 镜像内 DTB 必须带 `__symbols__`（`dtc -@`）；原厂 DTBO 的 fragment 按 4.19 基树编号，套主线 DTB 必 NOTFOUND → 必须刷 `sym-dtbo-proper.img`。**原厂 dtbo + 主线 boot = 弹回 Fastboot（"any key to shutdown"）**。
4. **USB 三连修复**（commit fdf8a8e / f685974 / 80926d1）：
   - ep0out 超时：DTS `&usb_1` 加 `qcom,select-utmi-as-pipe-clk;`（DTB=/tmp/m2091-fb8.dtb，157000B）。
   - 串口双读者：init 加 `/tmp/.emergency-shells-up` 幂等 guard。
   - ECM→NCM（macOS 无 CDC-ECM 驱动）；Mac 侧 en17 172.16.42.2 + `route add -net 172.16.42.0/24 -interface en17`；telnet 172.16.42.1:23 可用（`nc -s 172.16.42.2 172.16.42.1 23`）。
5. **kexec 已判死（四组独立实验全无声挂死）**：主线→Flyme、去 earlycon、--mem-min 避 TZ 区、主线→主线（CPU1-7 全下线）。pstore 显示 `kexec_core: Starting new kernel` 后无输出；`reboot=panic_warm` 未触发 → 无声挂死非 panic；CPU 下线全成功排除 machine_shutdown → 卡在 `machine_kexec` 最后 relocate 跳转，疑 QHEE/stage-2 内存权限拦截（现代 ABL+AVB 高通商业机型的铁律）。**不要再试 kexec**。
6. **大文件传输**：走 telnet 传二进制需 IAC 转义（0xFF→0xFF 0xFF），曾全被吞；ACM 串口只适合命令。**大文件进手机一律走 adb push（TWRP 下也可）**。
7. **打包链**：CI（`gh workflow run "Build m2091 BusyBox initramfs" --ref main`）→ `scripts/pack-recovery.py`（boot header v2，page 4096，64MB）。

---

## 3. 双系统架构（当前方案：dd 分区镜像按需切换）

- **boot11**：initramfs 只保留单一 Debian 路由（删除 WANT_MAINLINE / keycheck / kexec_flyme 路由，boot_flyme 残留为死代码），专注启动主线 Linux 7.3.8 并挂 `/mnt/custom/linux-rootfs.img`。
- **`scripts/to-linux.sh`**（Flyme → 主线）：`su -c "sh /vendor/custom/to-linux.sh"`，dd `mainline-boot.img` + `mainline-dtbo.img` → `conv=fsync` → SHA-256 回读校验 → `reboot`。
- **`scripts/to-flyme.sh`**（Debian → Flyme）：`sh /mnt/custom/flyme/to-flyme.sh`，dd `stock-boot.img` + `stock-dtbo.img` → 校验 → `reboot`。
- **镜像布局计划**：`/mnt/custom/flyme/stock-boot.img`（= flyme-repack.img）、`/mnt/custom/flyme/stock-dtbo.img`（= m2091-stock-dtbo-24m.img）、`/mnt/custom/mainline-boot.img`（= boot11）、`/mnt/custom/mainline-dtbo.img`（= sym-dtbo-proper.img）。
- **严禁**：不在 initramfs 里 dd；不碰 userdata；不格式化 custom。dd 后必须 `sync` + 回读校验才允许 reboot。
- **物理保底**：电源+音量下 → Fastboot，`fastboot flash boot` 随时刷回。
- **入口分工**：纯电源 → boot 分区（默认 Debian）；音量下+电源 → Fastboot；音量上+电源 → TWRP 救援。
- **recovery 定位（已决策）**：永久留给第三方 TWRP 当救援通道；**不**把 recovery 当主线入口（64MB 刚好塞满 boot11、无余量，且历史记录 recovery 路线被 AVB 拒过）。

---

## 4. 救援通道：第三方 TWRP（已验证）

- 文件：`downloads/twrp-meizu17pro/extracted/recovery.img`（来自 `342_Meizu_17_Pro.rar`，md5 `9aec1b2e`，64MiB）。
- 身份：`omni_meizu17pro-eng 10 QQ1D.200205.002 ... wzsx15.20200623`，TWRP `3.4.2b-0623`；内核 Flyme 4.19.81-perf（2020-05-15）。boot header v2，带 dtb(2,076,213B) + recovery_dtbo(1,541,488B) + AVB footer。
- **ADB 自启、免授权、直接 root**：`ro.adb.secure=0`、`ro.debuggable=1`；`init.recovery.adbd.rc` 中 adbd 未 disabled 且 `on fs && ro.debuggable=1 → setprop sys.usb.config adb`；`init.recovery.usb.rc` `on boot → setprop sys.usb.config adb`；`persist.sys.usb.config=adb`。实测 `adb shell id` = `uid=0(root) ... u:r:su:s0`。
- **挂载能力**：`twrp.fstab` 有 `/boot /dtbo /recovery /custom`；手动 `busybox mount /dev/block/bootdevice/by-name/custom /custom` 成功（ext4 rw），写入测试 `WRITE_OK`。
- 分区设备：boot→`/dev/block/sde11`、dtbo→`/dev/block/sde17`、recovery→`/dev/block/sda13`、custom；动态分区 system→`dm-0`、vendor→`dm-1`、system_ext→`dm-2`。
- 打不开的：`/data`（Flyme FBE 加密，recovery.log 报 `Error getting crypt footer and key`）——救援不需要它。
- 进入方式：当前 `fastboot reboot recovery` 可用（未被拦）；物理按键 = 音量上+电源。
- 原厂 recovery 备份：`backups/m2091-20261216-035727/recovery.img`（sha1 `5dc0d7c8…`，可刷回）。

---

## 5. Flyme 的 recovery 自恢复机制（17 Pro 版，已查清）

- 位置在 **vendor**（不是 16s Pro 那种 /system 三件套）：
  - `/vendor/etc/init/vendor_flash_recovery.rc`：`service vendor_flash_recovery /vendor/bin/install-recovery.sh`（class main, oneshot, user root）
  - `/vendor/bin/install-recovery.sh`：若 recovery 的 sha1 ≠ `5dc0d7c8…`，则 `applypatch` 用 boot（期望 sha1 `1ffe6af0…`，长度 268435456）为源、以 `/vendor/recovery-from-boot.p` 为补丁写回 recovery
  - `/vendor/recovery-from-boot.p`
- **为什么现在无害**：脚本两个源校验都对不上——
  - 原厂 recovery 备份 sha1 = `5dc0d7c8…`（脚本目标值）；现在 recovery = TWRP（分区 sha1 `cbff42a7…`）→ 走 applypatch 分支
  - 但 boot 前 256MB 的 sha1：原厂 boot 备份 `598ff907…`、flyme-repack `b550d023…`、boot11 `da1d7ae3…`，**无一等于 `1ffe6af0…`** → applypatch 源校验失败直接退出，碰不到 recovery
- **不能像 16s Pro 那样 mv 断根**：vendor 是 `shared_blocks` 特性的只读 ext4（system 同样），TWRP 下 remount rw 被内核拒绝；vendor 814.8M 已用满（剩 2.5MB）。离线改 vendor 镜像涉及分区重写类操作，被安全规则拦，已停手。
- **唯一真风险**：Flyme 整包 OTA 会重刷 boot+recovery → 别点系统更新。

---

## 6. 方案一（UEFI 音量键引导，进行中）

- 目标：edk2-sm8250 UEFI 刷进 boot 分区，开机音量键菜单选 Flyme / Debian，默认 Debian。
- 已找到项目：**Mu-Silicium**（`Project-Silicium/Mu-Silicium`，SM8250 UEFI）；Release v4.2 的 `UEFI-Images.zip` 有 `Mu-alioth-0.img`（小米 11X / Redmi K40，SM8250-AC，Android bootimg v1，1.97MB，md5 `913da5c0…`）。alioth `USE_CUSTOM_DISPLAY_DRIVER=0` → 走通用 `SimpleFbDxe`（适合跨面板）。
- **现状**：`Mu-alioth-0.img` 已刷到 boot 分区，**未做首测**（按电源键即启动它）。
- 已知：Renegade/Mu 支持列表无魅族机型；Device-Binaries 无魅族目录 → 需自建 m2091 设备包（至少 memory map/config map/按钮，显示可先用 SimpleFbDxe）。
- 第 1 步验证目标：ABL 是否愿意加载第三方 UEFI 镜像（有画面/花屏 = 通；全黑 = 死）。
- 辅助事实：`fastboot boot recovery.img` 不支持（`FAILED (remote: 'unknown command')`）。

---

## 7. 哈希 / 尺寸对照（排查用）

| 对象 | 值 |
|---|---|
| boot 分区大小 | 272,629,760 B（260 MiB）；recovery 67,108,864 B（64 MiB） |
| 原厂 boot 备份 sha1 | `60988dad43851dc1ea1f0534a8263addb7407ffe`（前 256MB：`598ff907dfd2323f9a536c3c3103796f131e3d70`） |
| flyme-repack.img sha1 | `1aaa9a44260c8506c3970ea62bbd8fb2215b8e23`（补零到 256MB：`b550d02376c43cd63f075d361147b40c77bcf659`） |
| boot11 补零到 256MB sha1 | `da1d7ae3534dde2c51cd45a7bc73ac20166c3ab3` |
| 原厂 recovery 备份 sha1 | `5dc0d7c829bf8b312af6436d9a7bfddc602d5464` |
| 当前 TWRP recovery 分区 sha1 | `cbff42a7eee9f7acdc46673751b88dfb2f17ec08` |
| 恢复脚本期望的 boot 源 sha1 | `1ffe6af06f7386c58884d3a161e9bc073e347399`（256MB） |

---

## 8. 环境 / 资产地图

- **Mac mini**（所有操作都在这台，执行环境每轮会漂移到云主机 vm，Bash 前必须 `manage_environment` 切回 Mac mini 并 `uname` 确认 Darwin）
  - 仓库：`/Users/tangshui/test/meizu17pro-dualboot`（branch main，最新 commit 2822e62；untracked `out/`、`downloads/` 产物勿删）
  - `/tmp/mainline-boot11.img`（纯 Debian 单路由 boot，md5 `e7494980…`）、`/tmp/flyme-repack.img`（Flyme 应急 boot，已验证可启动）、`/tmp/m2091-stock-dtbo-24m.img`（原厂 dtbo 截断 24MiB，**必须用 24m 版**）、`/tmp/m2091-fb8.dtb`（157000B 含 UTMI 修复）、`/tmp/ci-49736864061/linux-m2091-6/kernel/Image.gz`、`/tmp/ci-49774324316/initramfs-m2091-14/initramfs.cpio.gz`、`/tmp/uefi-test/Mu-alioth-0.img`
  - 工具：`/opt/homebrew/bin/{adb,fastboot,dtc,fdtoverlay}`，`gh` 已登录；`/tmp/phone-state.log` 手机状态监控（nohup `/tmp/phone-monitor.sh`）
  - 历史 pstore：`/tmp/boot5-console-ramoops.txt`、`/tmp/boot6-console-ramoops.txt`、`/tmp/boot10-kexec-ramoops.txt`（**敏感：含 IMEI/SN，勿外发勿提交**）
- **GitHub**：`tangshui9527/meizu17pro-dualboot`；CI 手动触发 `gh workflow run "Build m2091 BusyBox initramfs" --ref main`，下载 `gh run download <id> -D <dir>`；最近 initramfs run：`49774324316` → `initramfs-m2091-14`
- **手机**：序列号 `Z91QGEWQ22GTJ`；三入口：纯电源 → boot 分区，音量下+电源 → Fastboot，音量上+电源 → TWRP
- **文档参考**：`/Users/tangshui/Documents/Obsidian/Android-魅族16sPro-在役机-adb超时与rec自恢复与root机制-2026-12-07.md`

## 9. 标准操作循环

```bash
# A. 进 TWRP（当前 fastboot 可用）
fastboot reboot recovery
adb devices                         # 应显示 ... recovery
adb shell 'busybox mount /dev/block/bootdevice/by-name/custom /custom'   # 如 /custom 未挂

# B. 推文件到 /custom（TWRP adb，大文件走这里）
adb push out/sym-dtbo-proper.img /custom/mainline-dtbo.img
adb push /tmp/mainline-boot11.img /custom/mainline-boot.img
adb push /tmp/flyme-repack.img /custom/flyme/stock-boot.img
adb push /tmp/m2091-stock-dtbo-24m.img /custom/flyme/stock-dtbo.img
adb push scripts/to-linux.sh /custom/to-linux.sh

# C. 从 TWRP 刷 boot（dd + sync + 回读校验，参考 scripts/to-flyme.sh）
adb push /tmp/mainline-boot11.img /tmp/b.img
adb shell 'dd if=/tmp/b.img of=/dev/block/bootdevice/by-name/boot bs=4M conv=fsync && sync'

# D. 打补丁/走 fastboot 时
fastboot flash boot <img>；fastboot flash dtbo out/sym-dtbo-proper.img
```

## 10. 打包命令模板

```bash
python3 scripts/pack-recovery.py \
  --kernel /tmp/ci-49736864061/linux-m2091-6/kernel/Image.gz \
  --ramdisk /tmp/ci-49774324316/initramfs-m2091-14/initramfs.cpio.gz \
  --dtb /tmp/m2091-fb8.dtb \
  --output /tmp/mainline-boot<N>.img \
  --append-cmdline ' pstore.compress=none console=tty0 fbcon=font:TER16x32 clk_ignore_unused pd_ignore_unused cpuidle.off=1 loglevel=6 panic=15'
```
注意：`loglevel=6` 只影响屏幕，pstore 记录全部 printk。

## 11. 历史死路（勿再试）

- **kexec**（四连挂死，见 §2.5）
- `fastboot boot <img>`（魅族 ABL 返回 `unknown command`）
- 主线走 recovery 分区当入口（历史被 AVB 拒；且 64MB 塞满）
- `fastboot continue` 魅族假接受（"any key to shutdown"）
- 原厂 dtbo + 主线 DTB 组合
- initramfs 里 dd 写 boot 分区（死循环/截断风险，已禁区）
- CI 的 DTB（无 `-@`）不可引导；simplefb 显存区必须 `no-map`
- vm 云主机无法访问手机；busybox.net 预编译目录 404，initramfs 改动只能走 CI

## 12. 待办（按序）

1. 在 TWRP 里把 4 个镜像 + `to-linux.sh` 推进 `/custom`（§9 B 步），校验哈希
2. 从 TWRP 把 boot 刷回 `boot11` + 确认 dtbo = sym-dtbo-proper（或先保留 Mu-alioth-0.img 测 UEFI 首测，二选一）
3. 按电源键验证默认进 Debian（boot11 纯单路由）
4. 把 `to-flyme.sh` 放进 Debian（或 `/mnt/custom/flyme/`）并实测切换
5. UEFI 首测（方案一）：按电源键看 Mu-alioth-0.img 有无画面 → 有画面再谈建 m2091 设备包
6. 长期：Flyme 侧别点整包 OTA（会重刷 boot+recovery，干掉 TWRP）
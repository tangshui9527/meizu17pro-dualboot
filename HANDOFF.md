# 魅族 17 Pro 主线 Linux 双系统 — 交接文档

> 更新：2026-12-16 深夜
> 位置：广东罗定（设备在本地局域网，Mac mini 负责所有手机操作）
> 唯一目标：m2091（SM8250 kona）主线 Linux 7.3.8 + Flyme 双系统，不触碰 `userdata`、不格式化 `custom`。
> **路线更新（2026-12-16 20:40 实测通过）**：kexec 放弃；UEFI 方案一暂缓；dd 切换可作 B 计划；**最终采用「倒置布局」见第 0 节**——boot=Flyme、recovery=Debian、misc BCB `boot-recovery` 常驻（默认 Debian）。

---

## 0. 最新方案：倒置布局（2026-12-16 20:40 实测通过）

Flyme 不能住 recovery 槽（会进自带 recovery「准备中」死循环），但 **Debian 自己的 initramfs 不理会 `androidboot.mode=recovery`**。于是对调：

| 分区 | 当前实机内容 |
|---|---|
| boot（sde11） | Flyme `/tmp/flyme-repack.img`（sha256 `f3f3b7b6…`，Magisk root；正常模式启动，桌面正常） |
| dtbo（sde17） | 原厂 dtbo（24MiB，sha256 `3d125a03…`） |
| recovery（sda13） | **Debian recovery 镜像** `out/debian-recovery-avb.img`（64MiB，sha256 `e4ee8a20…`）：mainline 7.3.8 kernel+ramdisk+dtb（取自 mainline-boot11）+ 嵌入 `recovery_dtbo` = `sym-dtbo-proper` 的 dtbo 表（1,932,142B）+ 无签名 AVB hash footer |
| misc（sda3） | 前 32B = `boot-recovery`（常驻 latch）→ ABL 默认引导 recovery 槽 = Debian |

- **默认 Debian**：ABL 见 BCB `boot-recovery` 引导 recovery 槽并追加 `androidboot.mode=recovery`（实测 cmdline 有）；Debian initramfs 无视它，正常起 7.3.8 + NCM SSH。ABL **不清** BCB（连续两次 reboot 都回 Debian 实测）。
- **Debian → Flyme**：清空 misc 前 32B → reboot → BCB 空 → ABL 引导 boot 槽 = Flyme **正常模式**（实测进 Flyme 桌面、adb 可连、Magisk root 可用）。脚本 `scripts/to-flyme.sh`（cache 副本 `/tmp/cache/to-flyme.sh`，Debian 下先挂 cache 到 `/tmp/cache`）。
- **Flyme → Debian**：Flyme 内 Magisk root 写 BCB `boot-recovery` → reboot → ABL 引导 recovery 槽 = Debian（实测）。脚本 `scripts/to-linux.sh`（cache 副本 `/cache/to-linux.sh`：`su -c "sh /cache/to-linux.sh"`）。
- **cache 分区**（sda14，488M）：新增备份 `debian-recovery.img`（当前 recovery 槽镜像，64MiB），余 209M；旧 dd 方案 4 张镜像仍在。
- **救援**：recovery 槽不再是 TWRP；需要 TWRP 时音量下+电源进 Fastboot，从 Mac `fastboot flash recovery downloads/twrp-meizu17pro/extracted/recovery.img`（或 Flyme root 从 cache 写回）。原厂 boot/dtbo/TWRP 备份都在 `backups/`、`downloads/`、cache。
- **物理按键切换（2026-12-18 实测通过）**：BCB 为空时，关机后先按住音量上再按电源，ABL 会按 recovery 模式启动 recovery 槽 = Debian（实测 Debian 内核 cmdline 含 `androidboot.mode=recovery`，系统正常启动、SSH 正常）；因为 BCB 仍为空，这次 Debian 是**一次性启动**，下次正常重启会回到 Flyme。不按键则默认（BCB 空）启动 boot 槽 = Flyme。音量下+电源仍是 Fastboot。
- **旧 dd 切换脚本已替换**：`/vendor/custom/to-linux.sh` 与 `/vendor/custom/flyme/to-flyme.sh` 原有旧版 dd 脚本会覆盖 boot/dtbo（会破坏 Magisk 31.1 的 Flyme 引导），2026-12-18 已替换为 BCB 切换版，旧脚本备份于 `/data/adb/old-dd-scripts/`。Flyme 侧脚本同步放在 `/data/adb/to-linux.sh`、`/data/local/tmp/to-linux.sh`、`/cache/to-linux.sh`。
- **待补强**：当前 initramfs 不会在每次 Debian 启动时重写 BCB；所以靠物理键进 Debian 是一次性的，下一次正常重启回 Flyme。若要让 Debian 常驻默认，需在 Debian 里写入 BCB `boot-recovery`（或重打 initramfs 幂等写入）。

---

## 1. 旧方案状态记录（dd 切换，已被第 0 节倒置方案取代）

| 项 | 状态 |
|---|---|
| 手机当前系统 | **Debian（默认系统）**，SSH `root@172.16.42.1` 密码 `meizu`，kernel `7.3.8-dirty` |
| boot 分区 | `mainline-boot11.img`（纯 Debian 单路由 initramfs，sha256 `532f78a1…`） |
| dtbo 分区 | `out/sym-dtbo-proper.img`（sha256 `b5d18203…`） |
| recovery 分区 | **第三方 TWRP**（`downloads/twrp-meizu17pro/extracted/recovery.img`，md5 `9aec1b2e`）——救援通道 |
| misc 分区 | 已清空（全 0） |
| cache 分区（sda14）| 挂载在 Debian 的 `/tmp/cache`；存 4 张切换镜像：`mainline-boot.img`、`mainline-dtbo.img`、`stock-boot.img`、`stock-dtbo.img`（约 179M，余 273M） |
| /custom（sda18）| 97% 满（37M 余量），只有 `linux-rootfs.img`、`flyme/`、`to-linux.sh` 等，大镜像不要再放这里 |
| USB 网络（Debian gadget）| Mac 上服务名 “Meizu 17 Pro Mainline”（en17）需手动 `172.16.42.2/24`，网关 172.16.42.1，SSH 22 通 |

**切换命令（已实测双向成功）：**
- Debian → Flyme：`sh /tmp/custom/flyme/to-flyme.sh`（需先 `mount /dev/disk/by-partlabel/cache /tmp/cache`）
- Flyme → Debian：`su -c "sh /cache/to-linux.sh"`
- 两个脚本都会 dd 写 boot+dtbo → `conv=fsync` + `sync` → sha256 回读校验（不一致拒绝重启）→ `reboot`

**注意（踩过的坑）**：
- 脚本里 `stat` 必须加 `-L`（符号链接返回链接长度会误判）
- Flyme 侧 `/vendor/custom` 是只读，写不进去；脚本统一从 cache 分区找镜像
- Flyme 是 Magisk root；`su -c` 下复杂引号易碎，脚本落地成文件再执行
- 镜像路径不用符号链接（Debian/Flyme 挂载点不同），直接在脚本里遍历 `/cache /tmp/cache /mnt/cache`

---

## 2. 已验证的关键结论（累计）

1. **TLMM TrustZone panic 已修复**（commit `cce3631`）。
2. **UFS 挂死根因已修复**（commit `3bf10e6`）：regulator-fixed min≠max 致 defer。
3. **ABL/DTBO 规则**：boot 镜像 DTB 必须带 `__symbols__`；原厂 DTBO 对主线 DTB 必 NOTFOUND → 必须刷 `sym-dtbo-proper.img`。
4. **USB 三连修复**（fdf8a8e / f685974 / 80926d1）：UTMI pipe clock、幂等 emergency shell、ECM→NCM。
5. **kexec 判死**：四组实验全无声挂死，不要再试。
6. **BCB “boot-recovery” 引导 recovery 槽（2026-12-16 晚实测，已否定）**：
   - ABL 确实读 misc 前 32 字节 `boot-recovery` 去引导 recovery 槽；但**会做 AVB 校验**：无 AVB footer 的镜像直接 `fastboot-reason: avb` 弹 Fastboot。
   - 补上 TWRP 同款**无签名 AVB hash footer**（脚本 `scripts/add-avb-hash-footer.py`）后 ABL 放行，**但 Flyme 进不了桌面**——屏幕停在 “准备中，请稍候，请勿操作按键，否则可能会导致无法开机”（即 Flyme 自带 stock recovery）并无限重启 → Flyme 私有 init 认出了 `ro.boot.mode=recovery`。
   - 结论：recovery 槽不能放 Flyme；**但可以放 Debian（见第 0 节倒置方案，已实测）**。
7. **Flyme 的 recovery 自恢复脚本**（vendor 侧 `install-recovery.sh`）：boot 已换成 mainline-boot11，脚本期望源 sha1 `1ffe6af0…` 对不上 → 空转退出，不会覆盖 TWRP；**唯一风险 = Flyme 整包 OTA**（会重刷 boot+recovery，绝对别点）。
8. **大文件进手机走 adb/scp（Debian 侧 SSH 通），telnet 传二进制会被 IAC 吞**。

---

## 3. 镜像存放与切换架构（最终版）

- **boot 分区**：同一时刻只有一张 boot 镜像（A-only 单槽，260MiB）。Debian ↔ Flyme = dd 覆盖 boot + dtbo。
- **镜像库**：`cache` 分区（512MiB，ext4）：
  - `mainline-boot.img` = `/tmp/mainline-boot11.img`（md5 `e7494980…`）
  - `mainline-dtbo.img` = `out/sym-dtbo-proper.img`
  - `stock-boot.img` = `/tmp/flyme-repack.img`
  - `stock-dtbo.img` = `/tmp/m2091-stock-dtbo-24m.img`（必须 24m 版）
- **脚本**：`scripts/to-linux.sh`（Flyme 侧）、`scripts/to-flyme.sh`（Debian 侧）、`scripts/add-avb-hash-footer.py`（给镜像补 AVB hash footer，以后 recovery 槽试验用）。均已 commit。
- **严禁**：不在 initramfs 里 dd；不碰 userdata；不格式化 custom；dd 后必须回读校验才允许 reboot。
- **物理保底**：音量下+电源 → Fastboot；音量上+电源 → TWRP（音量下+电源进 Fastboot 在死机状态下也有效）。

---

## 4. 第三方 TWRP 救援通道（已验证）

- 文件：`downloads/twrp-meizu17pro/extracted/recovery.img`（来自 `342_Meizu_17_Pro.rar`，md5 `9aec1b2e`，64MiB）。
- `omni_meizu17pro-eng 10 QQ1D.200205.002 ... wzsx15.20200623`，TWRP `3.4.2b-0623`，boot header v2，带 dtb + recovery_dtbo(2,076,213B) + AVB footer。
- **ADB 自启、免授权、root**：`ro.adb.secure=0`、`ro.debuggable=1`、`persist.sys.usb.config=adb`；实测 `adb shell id` = uid=0 `u:r:su:s0`。
- 可读写 `/custom`（busybox mount 后）；`/data` 打不开（FBE，预期）。
- 进入：`fastboot reboot recovery` 或物理 音量上+电源。

---

## 5. 历史死路（勿再试）

- **kexec**（四连挂死）
- **BCB boot-recovery + Flyme 放 recovery 槽**（AVB 需 footer；加了 footer 进 Flyme stock recovery 死循环）
- `fastboot boot <img>`（`unknown command`）
- 把主线塞 recovery 槽当入口（历史被 AVB 拒 + 64MB 塞满）
- 原厂 dtbo + 主线 DTB 组合
- 从 auto-fallback 的 fastboot 刷机（`fastboot-reason: avb` 状态 USB 不稳，命令会卡）——必须音量下+电源手动进 Fastboot 再刷；且刷机期间停掉 `phone-monitor.sh`（每 3 秒 `fastboot devices` 会干扰）
- initramfs 里 dd 写 boot；CI 的 DTB（无 `-@`）
- 云主机 vm 无法访问手机，只做离线分析

---

## 6. 环境 / 资产地图

- **Mac mini**（执行环境每轮会漂移，Bash 前 `manage_environment` 切回并 `uname` 确认 Darwin）
  - 仓库：`/Users/tangshui/test/meizu17pro-dualboot`（main，最新 commit `241192e`）
  - 工具：`/opt/homebrew/bin/{adb,fastboot,dtc,fdtoverlay,sshpass}`
  - 手机访问：Debian = `sshpass -p meizu ssh root@172.16.42.1`（Mac 侧网络服务 “Meizu 17 Pro Mainline” 设 `172.16.42.2/24`）；Flyme/TWRP = `adb`；Fastboot = `fastboot`
  - 手机串号/序列号等敏感信息不入库、不外发
- **本地产物**（.gitignore 忽略）：`backups/m2091-20261216-035727/`、`out/`、`downloads/`、`/tmp/*.img`（重装即失，重要镜像已存 cache 分区）
- **CI**：`gh workflow run "Build m2091 BusyBox initramfs" --ref main`；最近 run `49774324316` → initramfs；`49736864061` → Linux 7.3.8 内核
- **文档参考**：`/Users/tangshui/Documents/Obsidian/Android-魅族16sPro-在役机-adb超时与rec自恢复与root机制-2026-12-07.md`

---

## 7. 打包命令模板

```bash
python3 scripts/pack-recovery.py \
  --kernel /tmp/ci-49736864061/linux-m2091-6/kernel/Image.gz \
  --ramdisk /tmp/ci-49774324316/initramfs-m2091-14/initramfs.cpio.gz \
  --dtb /tmp/m2091-fb8.dtb \
  --output /tmp/mainline-boot<N>.img \
  --append-cmdline ' pstore.compress=none console=tty0 fbcon=font:TER16x32 clk_ignore_unused pd_ignore_unused cpuidle.off=1 loglevel=6 panic=15'

# 给 recovery 槽镜像补无签名 AVB hash footer（TWRP 同款）
python3 scripts/add-avb-hash-footer.py <input.img> <out.img> --partition-name recovery
```

---

## 7.5 2026-12-17 更新：GPU 跑通 + 开机自启

- **GPU 已跑通**：实验 A 补丁（`patches/0003-a6xx-skip-secvid-trust-cntl.patch`，跳过会硬挂的 `SECVID_TRUST_CNTL` 写入）实测生效；`scripts/gputest.c` 提交测试 `SUBMIT r=0 / WAIT_FENCE r=0 / FAULTS=0`。详见 `docs/gpu-a650-bringup.md`（含 WAIT_FENCE 绝对超时坑、PM4 parity 包格式）。
- **开机自启**：`/etc/rc.local` + `/usr/local/sbin/{wdfeed.sh,wifi-up.sh}`（仓库 `scripts/boot/`）：debugfs、qcom_wdt 喂狗、WiFi QCA6390（关 power_save、MAC 90:f0:52:a9:5e:af）、`modprobe msm separate_gpu_kms=1`，冷启动实测全通过。
- **手机局域网 SSH**：`ssh root@192.168.31.17`（USB 仍是 `172.16.42.1`）。
- **apt 修复 + 清华源**：板子无 RTC，冷启动时间是 1970 → `apt update` 报 `Release file ... not valid yet`。已装 `ntpdate` 并在 `wifi-up.sh` 的 `dhclient` 后加 `ntpdate -u ntp.aliyun.com` 校时；`/etc/apt/sources.list` 改为 `mirrors.tuna.tsinghua.edu.cn`（bookworm / bookworm-updates / bookworm-security，原文件备份为 `sources.list.bak`）。
- **SSH 免密**：Mac mini 与笔记本的 `~/.ssh/id_ed25519.pub` 已写入手机 `/root/.ssh/authorized_keys`；两边 `~/.ssh/config` 加了 `Host m2091`（192.168.31.17, root），直接 `ssh m2091` 即可。

---

## 8. 待办 / 下一步

1. **可选**：把主线救援 initramfs 放进 recovery 槽（带 `add-avb-hash-footer.py` footer）——开机音量上+电源直接进主线救援系统（不看 recovery 模式），比 TWRP 更方便；需要先单独构建 `mainline-recovery.img` 并验证，**动 recovery 槽前确保手头有 fastboot 救回路径**。
2. **可选**：`/cache/to-linux.sh` 可能在 Flyme 清 cache 时被删 → 可把脚本另放 `/custom/to-linux.sh`（Flyme 里 `/vendor/custom/to-linux.sh` 只读可执行），脚本已兼容从 cache 读镜像。
3. **永不**：在 Flyme 里点整包 OTA。
4. 把 `downloads/` 加进 .gitignore。

---

## 9. 2026-12-17 晚：Debian 桌面 bring-up（触摸 / 电量计 / 旁路供电 / 电源键）

- 触摸 Synaptics S3706B（i2c13 0x20, rmi4）、Meizu m2091 panel 驱动、PM8150B FG gen4 / SMB5 旁路供电、电源键息屏/亮屏均已验证，见 `docs/m2091-debian-bringup.md`。
- 内核补丁：`patches/0004-m2091-touch-panel-power-bringup.patch`（`scripts/build-kernel-m2091.sh` 已自动应用）。
- 新驱动源码：`panel-driver/panel-meizu-m2091.c`、`power-driver/qcom_fg_gen4.c`、`power-driver/qcom_smb5.c`。
- 电源键脚本与 udev 规则：`scripts/m2091-powerkey.sh`、`scripts/udev/99-backlight-perms.rules`。
- 电池充电限制：`scripts/systemd/m2091-batt-limit.service`（开机启动 `m2091-batt-bypass.sh limit 80`：≥80% 停充，≤77% 恢复充电）。
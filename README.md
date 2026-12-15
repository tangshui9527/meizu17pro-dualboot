# Meizu 17 Pro (m2091 / SM8250) Android + mainline Linux dual-boot workspace

面向 **魅族 17 Pro（m2091，高通 SM8250 / 骁龙 865）** 的无损双系统工作区：保留现有 Flyme/Android 与 `userdata`，不格式化、不擦除任何用户分区。

> **当前阶段：阶段一（只读探测）+ 阶段二（原厂引导链无损备份）已完成；准备进入阶段三。**
> 已通过 fastboot 只读查询与 Android 侧探测确认：m2091 实际为 **A-only 单槽 + 独立 `recovery` 分区（64 MiB）**，不是 A/B 双槽；Bootloader 已解锁；Android 为 Flyme 9.3.1.1A（Android 11），Magisk `su` 可用。因此实际走 **分支 A**（`recovery` 分区 + initramfs 清理 BCB）。脚本仍同时兼容 A-only 与 A/B 设备。
> 阶段三的内核/initramfs/boot 镜像制作尚未开始；本仓库当前**不包含任何可刷写镜像**，也不要盲目 `fastboot flash`。

仓库地址：<https://github.com/tangshui9527/meizu17pro-dualboot>

## 安全边界

- `scripts/m2091_probe.sh`：只读探测；不写块设备、不 `setprop`、不 `reboot`、不 `fastboot`，只输出到 stdout。
- `scripts/backup_m2091.sh`：宿主机脚本；只从手机读取引导链分区并流式传回电脑，不向手机写入任何内容；对每个分区校验**字节数 + SHA-256**。
- 备份列表硬编码为引导链分区，**不包含** `userdata`、`super`、`metadata`。
- 备份目录 `backups/` 已被 `.gitignore` 排除，避免把数百 MB 镜像误推到公开仓库。

---

## 阶段一：只读探测

前置条件：手机已开启 USB 调试并能 `adb devices` 看到；建议有 root（Magisk `su` 或可用的 `adb root`），否则 `/dev/block/by-name`、`dmesg`、`/proc/device-tree` 可能不完整。

```bash
cd ~/test/meizu17pro-dualboot

# 确认设备与当前槽位
adb devices -l
adb shell getprop ro.product.device
adb shell getprop ro.boot.slot_suffix

# 推荐：root 模式跑完整探测，结果直接保存在电脑上
adb push scripts/m2091_probe.sh /data/local/tmp/m2091_probe.sh
adb shell "su -c 'sh /data/local/tmp/m2091_probe.sh'" > "m2091-probe-$(date +%Y%m%d-%H%M%S).txt" 2>&1

# 如果 adbd 本身可以 root（userdebug / adb root 可用）：
# adb root
# adb shell sh /data/local/tmp/m2091_probe.sh > "m2091-probe-$(date +%Y%m%d-%H%M%S).txt" 2>&1

# 无 root 的降级探测（部分段落可能为空）：
# adb shell sh /data/local/tmp/m2091_probe.sh > "m2091-probe-no-root.txt" 2>&1
```

脚本会输出：

1. 槽位信息（`ro.boot.slot_suffix` 及 `/proc/cmdline` 回退解析；m2091 预期为空，即单槽）。
2. `/dev/block/by-name/` 全量映射与大小（字节 + 人类可读），以及 `/dev/block/mapper/` 动态逻辑分区、`/proc/partitions`。
3. 是否存在 `recovery` / `recovery_a` / `recovery_b`，并判断 A-only / A/B 槽位布局与分支提示（仅提示，不代替人工确认）。
4. `boot_a`、`boot_b`、`dtbo_*`、`vbmeta*`、`misc`、`cache`、`system_b`、`vendor_b`、`product_b` 等候选容量（只读元数据，不读内容；`userdata` 只显示边界大小，绝不使用）。
5. `/proc/cmdline`、DRM connector、`/sys/class/graphics/fb0`、设备树面板节点、`dmesg` 面板/触摸关键字、`/proc/bus/input/devices`、`getevent -pl`、I2C/SPI 驱动绑定。

跑完后把生成的 `m2091-probe-*.txt` 全文发回来即可进入阶段三。

---

## 阶段二：原厂关键分区无损备份

前置条件：`adb` 可用，手机具备 root（`adb root` 或 `su` 授权给 shell）。脚本默认输出到 `backups/m2091-YYYYMMDD-HHMMSS/`，会先检查剩余空间，再逐个读取、校验、落盘。

```bash
cd ~/test/meizu17pro-dualboot
chmod +x scripts/m2091_probe.sh scripts/backup_m2091.sh
sh scripts/backup_m2091.sh

# 如果电脑上同时连着多台 adb 设备，指定目标序列号：
# ANDROID_SERIAL=192.168.31.17:5555 sh scripts/backup_m2091.sh

# 或指定输出目录：
# sh scripts/backup_m2091.sh ~/m2091-backups/original-$(date +%Y%m%d)
```

脚本会按设备实际存在的分区，备份以下引导链分区（同时覆盖 A-only 单槽与 A/B 双槽命名）：

| 分类 | 分区 |
|---|---|
| 主引导（单槽） | `boot` |
| 主引导（双槽，如有） | `boot_a`、`boot_b` |
| 供应商引导（如有） | `vendor_boot_a`、`vendor_boot_b`、`init_boot_a`、`init_boot_b` |
| DTBO | `dtbo`、`dtbo_a`、`dtbo_b` |
| AVB 校验（实际存在的） | `vbmeta`、`vbmeta_a`、`vbmeta_b`、`vbmeta_system`、`vbmeta_system_a`、`vbmeta_system_b` |
| BCB / 启动控制 | `misc` |
| 独立 Recovery（m2091 实际存在） | `recovery`、`recovery_a`、`recovery_b` |
| 校准数据（额外安全备份） | `persist` |

每个分区执行的核心只读数据通路（脚本内部等价于）：

```sh
# 读取 boot_a 的等效命令；脚本会对每个实际存在的分区执行并校验
adb exec-out "su -c 'dd if=/dev/block/by-name/boot_a bs=4194304 2>/dev/null'" > boot_a.img
# 如果 adbd 已是 root：去掉 su -c 包裹，直接 adb exec-out "dd if=... bs=4194304 2>/dev/null"
```

产出文件：

```text
backups/m2091-YYYYMMDD-HHMMSS/
├── boot_a.img
├── boot_b.img
├── dtbo_a.img
├── dtbo_b.img
├── vbmeta_a.img / vbmeta_b.img（或 vbmeta.img）
├── misc.img
├── recovery.img / recovery_a.img / recovery_b.img（如存在）
├── vendor_boot_*.img / init_boot_*.img（如存在）
├── SHA256SUMS
├── partition-sizes.tsv
└── device-info.txt
```

校验：

```bash
cd backups/m2091-YYYYMMDD-HHMMSS
shasum -a 256 -c SHA256SUMS      # macOS
# sha256sum -c SHA256SUMS        # Linux
```

注意：

- `misc` 保存 BCB（`boot-recovery` 等启动控制字段）。刷机/调试前先留好这份原始备份。
- 备份完成后先复制一份到离线存储；后续任何 `fastboot` 操作前都先确认该目录存在且校验通过。
- 本阶段不执行任何 `flash`、`erase`、`format`、`wipe`、`reboot` 操作。

---

## GitHub Actions

- **Validate scripts**（`.github/workflows/validate.yml`）：每次 push/PR 自动运行 `sh -n`、安全静态检查、`shellcheck`。
- **Build mainline arm64 kernel (SM8250 baseline)**（`.github/workflows/build-kernel.yml`）：手动 `workflow_dispatch`，从 Torvalds Linux 源码交叉编译 `Image.gz` 和 `sm8250*.dtb`，并上传 artifact。
  - 该 workflow 目前只产出**通用 SM8250 基线内核与 DTB**，不是 m2091 专用可启动镜像。
  - m2091 专用 DTS、initramfs（BCB 清理/按键路由）和 boot 镜像打包将在阶段三探测结果确认后加入。

触发示例（需要本机已登录 `gh`）：

```bash
gh workflow run build-kernel.yml -f kernel_ref=master
gh run list --workflow=build-kernel.yml
```

## 目录结构

```text
.
├── .github/workflows/
│   ├── validate.yml
│   └── build-kernel.yml
├── scripts/
│   ├── m2091_probe.sh      # 阶段一：Android 只读探测
│   └── backup_m2091.sh     # 阶段二：宿主机无损备份 + 校验
├── Makefile                # make check / make syntax / make safety-check
├── docs/
│   ├── phase-3-notes.md    # 阶段三待确认问题（不提前生成镜像）
│   └── porting-notes.md    # m2091 主线移植难度与推进顺序备忘
└── README.md
```

## 下一步

1. 阶段一只读探测已完成，脱敏结果见 `docs/m2091-device-facts.md`（原始 `m2091-probe-*.txt` 含 IMEI/序列号，未提交）。
2. 阶段二备份已完成：本地 `backups/m2091-20261216-035727/` 共 7 个分区（`boot`、`dtbo`、`vbmeta`、`vbmeta_system`、`misc`、`recovery`、`persist`），`SHA256SUMS` 全部 `OK`；请另拷一份到离线存储。
3. 按已确认的 A-only + 独立 `recovery` 路线走分支 A：制作 m2091 设备树、initramfs（BCB 清理与 Rootfs 挂载）和 `recovery` 启动镜像；在验证可启动前不做 `fastboot flash`。
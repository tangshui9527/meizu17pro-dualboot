# 魅族 17 Pro 主线 Linux 双系统 — 交接文档

> 日期：2026-12-16  位置：广东罗定（设备均在本地局域网）
> 唯一目标：m2091（SM8250 kona）主线 Linux 7.3.8 + Flyme 双系统，不触碰 `userdata`、不格式化 `custom`。

---

## 1. 当前状态（截至 16:04）

| 项 | 状态 |
|---|---|
| 手机 USB | **无任何枚举**（拔插后仍无）→ 主线内核大概率挂在 USB 控制器 probe 前 |
| boot 分区 | `mainline-fb-boot7.img`（SCM 内核 + 稳压器修复 DTB + 新 initramfs，未验证走到哪） |
| dtbo 分区 | `out/sym-dtbo-proper.img`（主线专用符号版，**刷回 Flyme 前必须换回原厂 dtbo**） |
| 屏幕 | 黑屏（loglevel=6 把 info 日志全藏了，黑屏≠没跑起来，以 pstore 为准） |
| Flyme | 可随时恢复：`/tmp/flyme-repack.img`（重组版已验证可正常启动）+ `/tmp/m2091-stock-dtbo-24m.img` |

**下一步第一件事：再拉一次 pstore**（见 §5 流程），确认 boot7 到底挂在哪一行。

---

## 2. 已验证的关键结论（全部有日志证据）

1. **TLMM TrustZone panic 已修复**（commit `cce3631`，SCM 代理读 `qcom_scm_io_readl` 替代裸读 GPIO 方向寄存器）。boot6 pstore：全程无 SError，UFS 完整 probe 成功（SAMSUNG KLUDG4UHDB，sda–sdf 全部 attach）。
2. **UFS 挂死根因已修复**（commit `3bf10e6`）：4 个 `regulator-fixed` 节点 min≠max 电压导致 `-EINVAL` probe 失败 → UFS/USB PHY supplier 永远 defer → 黑屏挂死。已改为 min=max（l17a=3.0V / l5a=0.88V / l2a=3.1V / l18a=0.9V）。
3. **initramfs 双路由逻辑**（`scripts/build-initramfs.sh` 生成的 `/init`）：
   - 默认：从 `/mnt/custom/flyme/` 解压原厂内核 → `kexec -l --dtb --command-line` → `kexec -e` 进 Flyme。**boot6 实测：kexec 启动后 pstore 无任何输出 = 被跳入的 Flyme 4.19 内核极早期挂死**（待查：kexec 参数/内存保留/DTB 合并）。
   - Vol+ 长按 1.5s 或 `/mnt/custom/boot-mainline.flag`：挂载 `linux-rootfs.img` → `switch_root` 进 Debian。
   - **boot7 起的改动**（commit 已 push）：挂载 custom 后无条件拉起 USB 网卡（ECM 172.16.42.1/24）+ telnetd:23；kexec 改为 cmdline 带 `kexec_flyme=1` 才执行（前有 20s 窗口）。
4. **ABL/DTBO 规则**：boot 镜像内 DTB 必须带 `__symbols__`（本地 `dtc -@` 编译，156,959B）；原厂 DTBO 的 90 个 fragment `target=<phandle>` 按 4.19 基树编号，套主线 DTB 必 NOTFOUND → 必须刷 `sym-dtbo-proper.img`。**原厂 dtbo 与主线 boot 组合 = 弹回 Fastboot（"any key to shutdown"）**。
5. **简单可行验证过的打包链**：CI 下载 `Image.gz` + 本地编译 DTB（`clang -E` 预处理 + `/opt/homebrew/bin/dtc -@`）+ `scripts/pack-recovery.py`（boot header v2, page 4096, 64MB）。

---

## 3. 疑点（boot7 黑屏无 USB 的候选原因，按优先级）

1. **USB 控制器仍 defer**：boot6 pstore 只到 kexec（4.3s），从没验证过主线侧 `a600000.usb` 是否 probe 成功。boot7 若 `88e3000.phy`/`a600000.usb` 仍缺供电或时钟 → gadget 永远不出。→ pstore 里看 `deferred probe pending` 行。
2. **initramfs 的 gadget 脚本在 m2091 上从未成功过**（laptop 时代也没起来过）。可能 configfs 挂载失败/UDC 不存在（`/sys/class/udc` 为空 → 需要 dwc3 qcom 切 peripheral 模式）。→ pstore 里看 `[m2091-router]` 行。
3. cont_splash 丢失 → 屏幕黑但系统活着（与 USB 缺失现象不矛盾，重点还是 pstore）。

---

## 4. 环境 / 资产地图

- **Mac mini**（所有操作都在这台，执行环境每轮会漂移到云主机 vm，Bash 前必须 `manage_environment` 切回 Mac mini 并 `uname` 确认 Darwin）
  - 仓库：`/Users/tangshui/test/meizu17pro-dualboot`（branch main，最新 commit：initramfs 路由改造；untracked `out/` 下产物勿删）
  - `/tmp/mainline-fb-boot7.img`（最新主线 boot）、`/tmp/flyme-repack.img`（Flyme 应急 boot，已验证可启动）、`/tmp/m2091-stock-dtbo-24m.img`（原厂 dtbo 截断到 24MiB，**直接 dd 的备份 25165912B 比分区大 88B 会刷写失败 Volume Full，必须用 24m 版**）
  - `/tmp/boot5-console-ramoops.txt`、`/tmp/boot6-console-ramoops.txt`（历史 pstore，**敏感：含 IMEI/SN，勿外发勿提交**）
  - 工具：`/opt/homebrew/bin/{adb,fastboot,dtc,fdtoverlay}`，`gh` 已登录
  - 本地 DTB 编译：DTS 拷到 `/tmp/linux-sparse/arch/arm64/boot/dts/qcom/` → `clang -E -nostdinc -undef -D__DTS__ -x assembler-with-cpp -Iinclude -Iinclude/uapi -Iarch/arm64/include/uapi -Iarch/arm64/boot/dts/qcom <dts> -o tmp.dts` → `dtc -q -@ -I dts -O dtb -Wno-unit_address_vs_reg -o out.dtb tmp.dts`
  - 内核源码树：`/tmp/linux-sparse`（v7.3.8 sparse checkout）
- **GitHub**：`tangshui9527/meizu17pro-dualboot`；CI 产物 `gh run download <id> -D <dir>`；内核构建 workflow 是 **workflow_dispatch 手动触发**（push 不自动跑）：
  - SCM 修复内核产物：run `49736864061` → `/tmp/ci-49736864061/linux-m2091-6/kernel/Image.gz`
  - 新 initramfs 产物：run `49747337099` → `/tmp/ci-49747337099/initramfs-m2091-8/initramfs.cpio.gz`
- **笔记本** `ssh tang@192.168.31.90`：仅备用（重启后 /tmp 已清空；SSH 依赖 key）
- **手机**：序列号 `Z91QGEWQ22GTJ`；ADB root 可用（`su -c`）；Fastboot 是唯一手动入口 = **长按 电源+音量下 ~10s**

## 5. 标准操作循环（全自动，除按键外）

```bash
# A. 拉主线测试：刷 sym dtbo + 主线 boot
adb reboot bootloader   # 或用户手动进 fastboot
fastboot flash dtbo out/sym-dtbo-proper.img
fastboot flash boot /tmp/mainline-fb-boot<N>.img
fastboot reboot
# 观察：ioreg 出现 "Meizu 17 Pro Mainline" (0x1d6b/0x0104) → 配 IP → telnet
networksetup -listallhardwareports   # 找到新 enX
sudo ifconfig enX 172.16.42.2/24 up
telnet 172.16.42.1 23                # 密码 root/meizu（如需）

# B. 拉 pstore（黑屏诊断）：刷原厂 dtbo + flyme boot
fastboot flash dtbo /tmp/m2091-stock-dtbo-24m.img
fastboot flash boot /tmp/flyme-repack.img
fastboot reboot
adb wait-for-device && adb shell getprop sys.boot_completed   # 等 =1
adb exec-out "su -c 'cat /sys/fs/pstore/console-ramoops-0'" > /tmp/boot<N>-console-ramoops.txt
```

## 6. 打包命令模板

```bash
python3 scripts/pack-recovery.py \
  --kernel /tmp/ci-49736864061/linux-m2091-6/kernel/Image.gz \
  --ramdisk /tmp/ci-49747337099/initramfs-m2091-8/initramfs.cpio.gz \
  --dtb <本地dtc -@编译的.dtb> \
  --output /tmp/mainline-fb-boot<N>.img \
  --append-cmdline ' pstore.compress=none console=tty0 fbcon=font:TER16x32 clk_ignore_unused pd_ignore_unused cpuidle.off=1 loglevel=6 panic=15'
```
注意：`loglevel=6` 只影响屏幕（安静），pstore 会记录全部 printk，诊断不受影响。要屏幕可读可临时改回 `initcall_debug loglevel=8`（刷屏飞快）。

## 7. 历史死路（勿再试）

- `fastboot boot` 不支持；recovery 路线被 AVB 拒；`fastboot continue` 魅族假接受（"any key to shutdown"）
- CI 的 DTB（无 `-@`）不可引导；simplefb 显存区必须 `no-map`；TLMM 禁用（notlmm）导致 UFS defer，非长久方案
- vm 云主机无法访问手机；busybox.net 预编译二进制目录已 404，initramfs 改动只能走 CI 构建（`gh workflow run "Build m2091 BusyBox initramfs" --ref main`）
- 原厂 dtbo + 主线 DTB 组合（ABL 合并必败）；笔记本 /tmp 的旧镜像全部随重启丢失

## 8. 待办（按序）

1. 拉 boot7 pstore → 定位 USB/黑屏在哪一行
2. 若 `a600000.usb` defer：继续追稳压器/时钟；若 gadget 脚本失败：修 `setup-usb-gadget.sh`（可能需要 dwc3 强制 peripheral 模式：`echo peripheral > /sys/devices/platform/.../usb@a600000/dwc3/*/mode` 类操作）
3. USB 通道打通后，telnet 进去现场调试 kexec（`boot_flyme` 的调用参数逐个验证），解决"kexec 后 Flyme 黑屏"
4. kexec 通了 → 默认路由恢复 Flyme；Vol+/flag → Debian；双系统成型
5. 长期：把 min=max 稳压器 + SCM 补丁的 CI 构建跑一次完整内核（当前 Image 是 SCM 版 + 本地 DTB，功能上已一致，仅 commit 对齐美观问题）

## 8. 2026-12-16 下午突破记录（USB 三连修复）

1. **ep0out 已修复**：根因是禁用 QMP PHY 后 dwc3 pipe clock 无父时钟，DEPCMD 全部超时。DTS `&usb_1` 加 `qcom,select-utmi-as-pipe-clk;`（commit fdf8a8e，DTB=/tmp/m2091-fb8.dtb 157000B）。
2. **串口双读者 bug 已修复**：init 里 `start_emergency_shells` 被无条件调用+emergency_shell 再调一次 → 两个 sh 抢读 ttyGS0，输入字节被随机分食（表现为命令字符被吞/乱序）。已加 /tmp/.emergency-shells-up 幂等 guard（boot9）。
3. **USB 网络已通**：macOS 无 CDC-ECM 驱动（media:none/cable unplugged），已切换 NCM（macOS/Linux/Win 原生支持，boot10，run 49756457438）。Mac 侧：en17 172.16.42.2，`route add -net 172.16.42.0/24 -interface en17`。**telnet 172.16.42.1:23 可用**，ping 0.9ms。
4. 当前刷机组合：boot=boot10（主线），dtbo=sym-dtbo-proper。
5. 注意：**不要在 UDC 绑定状态下从串口改 configfs/解绑 UDC** —— ACM 会瞬间消失，通道全断（boot9 事件）。改 gadget 配置前先把持久化脚本推到手机 /tmp 后台执行。
6. 监控：/tmp/phone-state.log；下一个大目标：kexec 跳 Flyme 黑屏（现在有 telnet 可现场调试 boot_flyme）。

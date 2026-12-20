# m2091 体检报告 2026-12-20

## 结论摘要
- 本次启动（boot `27764ea5...`，2026-12-20 11:40:13 CST 起，已运行约 38 分钟）系统整体可用：systemd `running`，无 failed 单元（system/user tang），26 个 m2091-* 已加载单元除预期 inactive 的 watcher/guard/heartbeat service 外均正常。
- 最近一轮用户态修复大多已生效：BCB 保持 Debian/recovery、fake-hwclock 加载正常、`/tmp` 按 fstab 挂为 tmpfs、sleep/suspend/hibernate 已 masked、logind 电源键/空闲动作已按配置忽略、waydroid-guard 已改为 `KillMode=mixed`、相关 m2091 systemd 单元权限为 644、`/etc/init.d/README` 目标文件存在（非断链）。
- 仍有几个非安全/非根分区空间类隐患：本次启动 12:12:48-52 发生过一次 UFS `ufshcd` 电源模式恢复失败并触发 host reset（已恢复）；历史上存在大量 `unclean` boot 记录（尤其 2026-12-20 凌晨时段），但本次 boot 尚不足以判定已消失。
- 音频“早期 q6asm/q6adm 报错”可确认为本次开机早期（11:40:04-11:40:07）历史残留；本次启动后段仅见 12:08:21 的 DBGADM 调试日志（6 行，无 q6asm/q6adm error），未见新的 q6asm/q6adm 报错。

## 发现的问题

### P1
1. **历史存在大量 unclean boot，当前仅本次 boot 正常运行中，尚不能证明卡死问题已根除**
   - 现象：`/var/log/m2091-health/boot-history.log` 显示大量 `status=unclean`；`journalctl --list-boots` 也显示近期多次短时 boot。最近三条记录中 11:07:13/11:07:44 两条为 `first-or-clean/unclean` 交替，当前 boot（11:07:44 记录对应 27764ea5）仍被记录为 `unclean`（记录时间 11:07:44，早于 systemd 完整启动后的状态收敛，需结合后续下次启动判断）。
   - 证据：
     - `journalctl --list-boots --no-pager | tail -20`：`-2 8ea32... 10:55:30-11:07:17`，`-1 1cb8... 11:07:39-11:36:03`，`0 27764... 11:40:13-12:18:12`。
     - `tail -40 /var/log/m2091-health/boot-history.log`：`2026-12-20 10:55:07 ... 8ea32... status=first-or-clean`，`2026-12-20 11:07:13 ... 1cb8... status=first-or-clean`，`2026-12-20 11:07:44 ... 27764... status=unclean`；此前 04:53:01-04:53:49 等有多次短 boot 且多为 unclean。
     - `journalctl -b | grep watchdog/hardlockup/stall/oops/panic/rcu stall/hung task`（排除 cmdline 中 softlockup_all_cpu_backtrace）仅见：`Dec 20 11:40:17 ... m2091-wifi-selfheal.service ... watchdog ... Started`（服务名，非内核看门狗事件）。
   - 影响：说明历史上存在异常重启/卡死/非干净关机风险；但本次 boot 目前无内核 panic/oops/hardlockup/rcu stall 证据。
   - 是否建议现在修：不建议现在盲修（需观察后续 boot 周期）。建议仅做只读观测与日志取证。

2. **本次启动发生过一次 UFS 错误恢复（已自动恢复，但说明存储链路仍有波动）**
   - 现象：12:12:48-12:12:52 内核报告 UFS power mode change failed / host reset，随后恢复到 operational。
   - 证据：
     - `dmesg -T | grep -iE 'warning|bug|error|fail|timeout|lockup|stall|oops|panic|rcu' ...` 尾部：`[Sun Dec 20 12:12:48 2026] ufshcd-qcom 1d84000.ufshc: ... failed ...`、`link startup failed 1`、`Host init failed 1`。
     - `journalctl -b -p warning..err` 尾部为同一 UFS TSTBUS dump + `ufshcd_dme_change_power_mode: power mode change failed 5`（12:12:51-52）。
     - `journalctl -b -k` / `kernel-live.log` 尾部：`[1972.387784] ... negotiated gear tx/rx=3/3 lane=2/2 rate=A ...`、`[1972.389589] ufshcd_err_handler finished; HBA state operational`。
   - 影响：单次可恢复错误可能导致短暂 I/O 抖动；若频繁出现会影响稳定性。
   - 是否建议现在修：暂不现场操作（涉及内核/存储子系统）；建议持续观察频率。

### P2
3. **用户级 PipeWire/WirePlumber 的配置目录属主异常（被 root 拥有），但当前服务运行正常**
   - 现象：`/home/tang/.config/pipewire` 与 `/home/tang/.config/wireplumber` 为 root:root，而其下 conf.d 和配置文件为 tang:tang。
   - 证据：
     - `ls -la /home/tang/.config/ | head`：`drwxr-xr-x 3 root root ... pipewire`，`drwxr-xr-x 3 root root ... wireplumber`。
     - `stat -c '%a %U %G %n' ...`：`755 root root /home/tang/.config/pipewire`，`755 root root /home/tang/.config/wireplumber`；子目录/文件为 `tang tang 644/755`。
     - `systemctl --user -M tang@ status pipewire wireplumber`：两者均 `active (running)`。
   - 影响：后续 tang 用户自身写入/更新这些目录下配置可能失败；当前未造成服务失败。
   - 是否建议现在修：可低风险修复（仅 chown 目录，不改内容、不重启服务）。

4. **PipeWire 用户服务存在重复/冗余单元噪声（filter-chain 依赖失败反复出现）**
   - 现象：本次 boot 日志中多次出现 tang 用户会话里 `filter-chain.service` / `wireplumber.service` 依赖失败；但当前用户会话中 pipewire/wireplumber/pipewire-pulse 实际运行中。
   - 证据：
     - `journalctl -b -p warning..err ...`：从 11:40:14 起多次 `Dependency failed for filter-chain.service ...` 与 `wireplumber.service ...`（不同用户会话 PID）。
     - `systemctl --user -M tang@ list-unit-files --state=enabled | grep pipewire|wireplumber|filter`：`filter-chain.service enabled`，同时 pipewire/wireplumber/pipewire-pulse 也 enabled。
     - `ps ...`：`/usr/bin/pipewire -c filter-chain.conf` 正在运行（PID 15139），同时 `pipewire`/`wireplumber`/`pipewire-pulse` 也运行。
     - `systemctl --user -M tang@ status pipewire wireplumber`：active (running)。
   - 影响：日志噪声大，掩盖真实问题；可能是历史配置残留导致重复尝试。
   - 是否建议现在修：可后续清理（用户态 unit 启用项/配置梳理），不需重启机器。

5. **`/var/tmp` 存在旧的大镜像/调试产物（非根分区，但占用 userdata）**
   - 现象：`/var/tmp` 下有两个 64M 镜像和 28M irqwatch 日志等调试文件。
   - 证据：
     - `find /var/tmp -maxdepth 2 -type f -size +10M -exec ls -lh {} \;`：`64M ... adsp-nomap-avb.img`，`64M ... debian-recovery-mic-avb.img`，`28M ... m2091-irqwatch-local.log`。
     - `du -xh --max-depth=1 /var/tmp`：总计 `156M /var/tmp`。
   - 影响：占用 `/mnt/debian-root`（sda24）空间；irqwatch 日志持续增长会增加噪声。
   - 是否建议现在修：可按需清理旧调试产物（用户确认后删除）；不建议自动删。

### P3
6. **`m2091-audio-init.service` / `m2091-mic-route.service` 本次 boot 无 journal 输出（但单元状态为 active/exited）**
   - 现象：两者在 `systemctl list-units` 中显示 `active (exited)`，但 `journalctl -b -u ...` 无条目。
   - 证据：
     - `systemctl list-units --all --no-pager 'm2091-*'`：`m2091-audio-init.service ... active exited`，`m2091-mic-route.service ... active exited`。
     - `journalctl -b -u m2091-audio-init.service --no-pager`：`-- No entries --`；`journalctl -b -u m2091-mic-route.service --no-pager`：`-- No entries --`。
   - 影响：排障信息不足；不一定表示功能失败。
   - 是否建议现在修：可选，给脚本增加明确日志输出（用户态脚本改动）。

7. **健康日志中的 `heartbeat-before-*.log` 内容疑似异常重复（同一批样本被写入多个文件）**
   - 现象：随机抽查多个 `heartbeat-before-*.log`，内容完全相同（同一时间戳 2026-12-19 11:44:03-11:45:55）。
   - 证据：
     - `for f in /var/log/m2091-crash/*; do ... head -5 ...; done | tail -60`：多个不同 boot ID 的 `heartbeat-before-*.log` 均显示相同 5 行样本（uptime=21.21/30.10/65.10/98.11/133.12，waydroid=active）。
   - 影响：崩溃前心跳取证可信度下降，影响后续卡死定位。
   - 是否建议现在修：建议后续检查 `m2091-health-*` 脚本的采集/轮转逻辑（用户态脚本）。

8. **`pstore` 为空，且 cmdline 启用了 panic/lockup 回溯但缺少 ramoops 落盘证据路径**
   - 现象：`/sys/fs/pstore/` 为空；cmdline 有 `panic=15 hardlockup_all_cpu_backtrace=1 softlockup_all_cpu_backtrace=1`，但本次未见 pstore crash 记录。
   - 证据：
     - `ls -la /sys/fs/pstore/`：仅 `.` `..`。
     - `cat /proc/cmdline`：包含 `panic=15 ... hardlockup_all_cpu_backtrace=1 softlockup_all_cpu_backtrace=1 ...`。
     - `dmesg`/`journalctl -b` 无 pstore/ramoops/oops/panic 记录。
   - 影响：若发生瞬时死机，可能缺少持久化崩溃现场。
   - 是否建议现在修：不建议现在改（可能涉及设备树/内核/保留内存配置）。

## 已验证正常的修复

1. **BCB 固定为 Debian/recovery 启动链**
   - 证据：`systemctl is-enabled m2091-bcb-debian.service` => `enabled`；`systemctl show ...` => `ActiveState=active`，`Result=success`；`journalctl` 无该单元报错；脚本 `/usr/local/sbin/m2091-bcb-debian.sh` 含 `boot-recovery` 检查/写入/校验逻辑（`grep -n 'BCB\|debian' ...` 可见）。

2. **fake-hwclock 加载修复生效（1970 RTC 场景下系统时间已恢复）**
   - 证据：`systemctl is-enabled m2091-fakeclock-load.service` => `enabled`，状态 `active (exited)`；日志：`Dec 20 12:02:35 ... fake-hwclock[12424]: Sun Dec 20 04:02:35 AM UTC 2026`，`Finished m2091-fakeclock-load.service`。
   - `timedatectl status`：`Local time: Sun 2026-12-20 12:17:20 CST`，`System clock synchronized: yes`，但 `RTC time: Wed 1970-12-09 13:46:26`（RTC 仍异常，属硬件/底层问题；用户态恢复生效）。
   - `/etc/fake-hwclock.data`：`-rw-r--r-- 1 root root 20 Dec 20 12:02 ...`，内容 `2026-12-20 04:02:35`。

3. **/tmp 已按 fstab 挂载为 tmpfs（非磁盘目录）**
   - 证据：`grep -n '/tmp' /etc/fstab` => `9:tmpfs /tmp tmpfs rw,nosuid,nodev,size=512M 0 0`。
   - `findmnt /tmp` => `tmpfs tmpfs rw,nosuid,nodev,relatime,size=524288k`；`mount | grep ' /tmp '` 一致；`systemctl show tmp.mount` => `ActiveState=active`，`SubState=mounted`，`FragmentPath=/run/systemd/generator/tmp.mount`。

4. **sleep/suspend/hibernate 目标已屏蔽**
   - 证据：`systemctl status sleep.target suspend.target hibernate.target hybrid-sleep.target` 均为 `masked (Reason: Unit ... is masked.) / inactive (dead)`。
   - `systemctl is-enabled ...` 全部 `masked`。
   - `/etc/systemd/system/sleep.target` 等均为指向 `/dev/null` 的软链（`ls -la` 显示 `lrwxrwxrwx ... -> /dev/null`）。

5. **logind 电源键/休眠键/空闲动作配置已按预期忽略**
   - 证据：`/etc/systemd/logind.conf.d/10-m2091-powerkey.conf`：`HandlePowerKey=ignore`、`HandleSuspendKey=ignore`、`IdleAction=ignore`。
   - `/etc/systemd/logind.conf` 中相关项仍为注释默认值（未冲突覆盖）。

6. **m2091-waydroid-guard 的 KillMode 已修复为 mixed**
   - 证据：`/etc/systemd/system/m2091-waydroid-guard.service` 第 6 行：`KillMode=mixed`。
   - 本次 boot 日志中虽有 11:44:17/11:54:36 的旧警告“Unit uses KillMode=none...”，但那是修复前/修复中 daemon-reload 时的历史日志；当前文件内容已为 `mixed`。

7. **m2091 关键 systemd 单元权限已归一为 644（world-readable）**
   - 证据：`stat -c '%a %n' ...` 对 `m2091-health-boot.service`、`health-heartbeat.service/timer`、`kernel-log.service`、`wifi-selfheal.service`、`cpuidle-guard.service`、`waydroid-guard.service/timer` 均为 `644`。
   - 日志中 11:44/11:54/11:57 的 “marked world-inaccessible” 为本次 boot 早期历史告警，当前文件权限已正常。

8. **/etc/init.d/README 断链已消失（目标存在）**
   - 证据：`ls -la /etc/init.d/README` => `lrwxrwxrwx ... /etc/init.d/README -> /usr/share/doc/sysv-rc/init.d-README`；`readlink -f` 指向该目标；`test -e /usr/share/doc/sysv-rc/init.d-README && echo yes` => `yes`。

## 建议下一步修复的小问题（不需重启/不需改内核或设备树）

1. **修复 tang 配置目录属主（低风险）**
   - 文件/目录：`/home/tang/.config/pipewire`、`/home/tang/.config/wireplumber`
   - 现状证据：两者属主为 `root:root`，子项为 `tang:tang`。
   - 建议改法（用户确认后执行）：`chown tang:tang /home/tang/.config/pipewire /home/tang/.config/wireplumber`（不改子文件内容，不重启服务）。

2. **清理用户态 PipeWire 冗余/冲突配置的噪声来源（需先人工确认用途）**
   - 文件/范围：`/home/tang/.config/systemd/user/`（若存在 filter-chain 相关用户级覆盖）、`/home/tang/.config/pipewire/pipewire.conf.d/`、`/home/tang/.config/wireplumber/wireplumber.conf.d/`；以及当前启用的 `filter-chain.service` 用户单元。
   - 现状证据：`filter-chain.service` enabled，日志反复出现依赖失败；但 `pipewire -c filter-chain.conf` 进程也在运行。
   - 建议改法：先备份后仅调整用户级 unit/配置（不触 system 服务，不重启机器）；目标是保留一套明确的 Meizu 音频链路，避免重复拉起。

3. **为 m2091-audio-init / m2091-mic-route 增加可见日志**
   - 文件：`/usr/local/sbin/m2091-audio-init.sh`、`/usr/local/sbin/m2091-mic-route.sh`（以及对应 service 的 `ExecStart`/`StandardOutput` 配置，如需）。
   - 现状证据：服务 `active (exited)` 但 `journalctl -b -u ...` 无条目。
   - 建议改法：脚本中关键步骤输出到 stdout/stderr（或 logger），便于下次只读核验。

4. **修复 m2091 健康采集脚本的 heartbeat-before 重复写入问题（用户态脚本）**
   - 文件：`/usr/local/sbin/m2091-health-*.sh`（重点检查 boot/crash/heartbeat 相关脚本）。
   - 现状证据：多个 `heartbeat-before-*.log` 内容重复。
   - 建议改法：按 boot_id/时间窗口去重写入，避免覆盖或错误复用同一缓存文件。

5. **清理 `/var/tmp` 旧调试产物（经用户确认）**
   - 文件：`/var/tmp/adsp-nomap-avb.img`（64M）、`/var/tmp/debian-recovery-mic-avb.img`（64M）、可选轮转 `/var/tmp/m2091-irqwatch-local.log`（28M，仍在增长）。
   - 现状证据：`du -xh --max-depth=1 /var/tmp` 总计 156M。
   - 建议改法：确认不再需要后删除旧镜像；对 irqwatch 日志设置 logrotate/大小上限（用户态配置）。

## 需要后续讨论或涉及内核/设备树/分区/安全的项目

- **UFS 存储链路错误恢复（本次 boot 12:12:48-52）**：`ufshcd-qcom` power mode change failed / host reset 后恢复，可能与内核 UFS/PM/时钟/电源管理相关；需要内核日志持续观测与代码/DT 排查。
- **历史大量 unclean boot/疑似卡死**：虽本次 boot 暂无 panic/oops/hardlockup/rcu stall 证据，但 boot-history 显示频繁 unclean；需要结合更长时间观察、串口/ramoops/last_kmsg 策略（可能涉及内核/保留内存/引导链）。
- **RTC 仍为 1970（硬件时钟不可用）**：用户态 fake-hwclock 已兜底，但 RTC 本身异常（`timedatectl` 显示 RTC 1970）；根因可能在 PMIC/RTC 驱动或硬件。
- **pstore/ramoops 持久化崩溃现场缺失**：`/sys/fs/pstore/` 空，当前 cmdline 有 panic/lockup 参数但无持久化证据；若要增强取证，可能涉及设备树 reserved-memory/ramoops 或内核配置。
- **根分区（/dev/loop0, /）使用率 66%（仅记录，不处理）**：`df -h` 显示 819M 中已用 519M。
- **安全相关项目（按要求未深入）**：SSH/Samba 对外监听、root 登录策略、服务暴露面等本次仅做存在性观察，未做安全审计。

## 关键命令与输出摘录

### 系统概况 / 资源 / 温度
```bash
$ uname -a
Linux meizu-m2091 7.3.8-dirty #11 SMP PREEMPT Sat Dec 19 14:54:52 CST 2026 aarch64 GNU/Linux

$ cat /etc/os-release
PRETTY_NAME="Debian GNU/Linux 13 (trixie)"
VERSION_ID="13"

$ uptime; date
 12:17:12 up 37 min,  2 users,  load average: 0.59, 0.39, 0.84
Sun Dec 20 12:17:12 CST 2026

$ free -h; swapon --show
Mem: 7.4Gi total, 1.3Gi used, 4.7Gi free, 63Mi shared, 1.7Gi buff/cache, 6.1Gi available
Swap: 2.0Gi total, 0B used (/mnt/debian-root/swapfile)

$ for z in /sys/class/thermal/thermal_zone*/temp; do echo "$(cat $(dirname $z)/type): $(cat $z)"; done | tail
cpu3-thermal: 38600
cluster0-thermal: 43200
cluster1-thermal: 46300
cpu4-top-thermal: 42400
cpu5-top-thermal: 48600
cpu6-top-thermal: 48200
```

### systemd / m2091 单元
```bash
$ systemctl is-system-running
running

$ systemctl --failed --no-pager
0 loaded units listed.

$ systemctl list-units --all --no-pager 'm2091-*'
... 26 loaded units listed ...
m2091-audio-init.service active exited
m2091-bcb-debian.service active exited
m2091-fakeclock-load.service active exited
m2091-health-boot.service active exited
m2091-health-heartbeat.timer active waiting
m2091-kernel-log.service active running
m2091-mic-route.service active exited
m2091-waydroid-guard.service inactive dead
...
```

### 启动日志（本 boot）
```bash
$ journalctl -b -p warning..err ... (过滤 sysv-generator/perf/PMU/TSTBUS_)
Dec 20 11:40:16 meizu-m2091 chronyd[558]: Forward time jump detected!
... 多次 filter-chain/wireplumber Dependency failed (用户会话)
... 11:44/11:54/11:57 出现过 m2091 单元 world-inaccessible / KillMode=none 警告（历史时刻）
... 12:12:52 kernel: ufshcd-qcom ... Failed to restore power mode, err = 5 / Host init failed 1

$ dmesg -T | grep -iE 'warning|bug|error|fail|timeout|lockup|stall|oops|panic|rcu' ...
[Sun Dec 20 11:40:04-07 2026] qcom-q6adm/q6asm_dai ... q6asm_dai_prepare: stream reg failed ret:-22 (开机早期)
[Sun Dec 20 12:12:48 2026] ufshcd-qcom 1d84000.ufshc: ... power mode change failed 5 ... Host init failed 1
```

### 最近修复核验
```bash
$ systemctl show m2091-bcb-debian.service -p ActiveState -p Result -p ExecStart
ActiveState=active
Result=success
ExecStart={ path=/usr/local/sbin/m2091-bcb-debian.sh ; ... }

$ timedatectl status
RTC time: Wed 1970-12-09 13:46:26
System clock synchronized: yes

$ ls -la /etc/fake-hwclock.data; tail -n 2 /etc/fake-hwclock.data
-rw-r--r-- 1 root root 20 Dec 20 12:02 /etc/fake-hwclock.data
2026-12-20 04:02:35

$ findmnt /tmp; grep -n '/tmp' /etc/fstab
/tmp tmpfs tmpfs rw,nosuid,nodev,relatime,size=524288k
9:tmpfs /tmp tmpfs rw,nosuid,nodev,size=512M 0 0

$ systemctl is-enabled sleep.target suspend.target hibernate.target hybrid-sleep.target
masked / masked / masked / masked

$ grep -nE 'HandleLidSwitch|HandlePowerKey|HandleSuspendKey|IdleAction' /etc/systemd/logind.conf.d/10-m2091-powerkey.conf
2:HandlePowerKey=ignore
3:HandleSuspendKey=ignore
5:IdleAction=ignore

$ grep -n 'KillMode' /etc/systemd/system/m2091-waydroid-guard.service
6:KillMode=mixed

$ stat -c '%a %n' /etc/systemd/system/m2091-*-{boot,heartbeat,heartbeat.timer,kernel-log,wifi-selfheal,cpuidle-guard,waydroid-guard,waydroid-guard.timer}.*
644 ...

$ ls -la /etc/init.d/README; test -e /usr/share/doc/sysv-rc/init.d-README && echo yes
lrwxrwxrwx 1 root root 36 Mar 11  2025 /etc/init.d/README -> /usr/share/doc/sysv-rc/init.d-README
yes
```

### 音频（只读）
```bash
$ pactl info
Connection failure: Connection refused

$ wpctl status
Could not connect to PipeWire

$ systemctl --user -M tang@ status pipewire wireplumber --no-pager -l
pipewire.service active (running)
wireplumber.service active (running)

$ find /home/tang/.config -maxdepth 3 -type f \( -name '*meizu*spk*' -o -name '*meizu*mic*' ... \)
/home/tang/.config/pipewire/pipewire.conf.d/50-meizu-mic.conf
/home/tang/.config/pipewire/pipewire.conf.d/50-meizu-spk.conf
/home/tang/.config/wireplumber/wireplumber.conf.d/51-meizu-audio.conf

$ dmesg -T | grep -c -iE 'q6asm|q6adm'
305
$ journalctl -b --no-pager | grep -c -iE 'q6asm|q6adm|copp'
6
$ journalctl -b --no-pager | grep -iE 'q6asm|q6adm|copp' (head/tail)
12:08:21 ... DBGADM ... (无 q6asm/q6adm error)
```

### 显示 / GPU / RustDesk
```bash
$ xrandr --display :99 --query | head
Screen 0: minimum 64 x 64, current 1920 x 1080, maximum 32767 x 32767
DUMMY0 connected 1920x1080+0+0 0mm x 0mm

$ glxinfo -display :99 | grep -E 'OpenGL vendor|OpenGL renderer|OpenGL version'
OpenGL vendor string: Mesa
OpenGL renderer string: llvmpipe (LLVM 19.1.7, 128 bits)
OpenGL version string: 4.5 (Compatibility Profile) Mesa 25.0.7-2+deb13u1

$ ls -la /dev/dri/
card0, card1, renderD128
$ for c in /sys/class/drm/card*/device/driver; do echo "$(dirname $(dirname $c)) -> $(readlink -f $c)"; done
/sys/class/drm/card0 -> /sys/bus/platform/drivers/adreno
/sys/class/drm/card1 -> /sys/bus/platform/drivers/msm_dpu

$ ls -la /etc/systemd/system/rustdesk.service.d/
10-m2091.conf
20-force-cpu-drm.conf

$ systemctl is-active rustdesk
active

$ cat /sys/class/backlight/panel0-backlight/brightness
No such file or directory
```

### 网络 / 存储 / 挂载
```bash
$ ip -br addr
wlp1s0 UP 192.168.31.17/24 ...

$ iw dev wlp1s0 link
Connected to a4:39:b3:71:b2:bd (on wlp1s0)
SSID: YYDS
signal: -52 dBm
rx bitrate: 1080.6 MBit/s ... tx bitrate: 960.7 MBit/s ...

$ systemctl is-enabled ssh sshd smbd bluetooth
enabled / alias / enabled / enabled

$ df -hT / /var /var/log /var/tmp /tmp /mnt/debian-root
/dev/loop0 ext4 819M 520M 276M 66% /
/dev/sda24 f2fs 106G 38G 68G 36% /var
...
tmpfs tmpfs 512M 17M 496M 4% /tmp

$ du -xh --max-depth=1 /var/tmp | sort -h | tail
156M /var/tmp
```

### 启动/崩溃历史
```bash
$ journalctl --list-boots --no-pager | tail -5
-2 8ea32a62... Sun 2026-12-20 10:55:30 CST Sun 2026-12-20 11:07:17 CST
-1 1cb8722d... Sun 2026-12-20 11:07:39 CST Sun 2026-12-20 11:36:03 CST
 0 27764ea5... Sun 2026-12-20 11:40:13 CST Sun 2026-12-20 12:18:12 CST

$ tail -5 /var/log/m2091-health/boot-history.log
2026-12-20 04:36:00 +0800 boot_id=...a085... status=unclean
2026-12-20 04:53:01 +0800 boot_id=...2485... status=unclean
2026-12-20 10:55:07 +0800 boot_id=...8ea3... status=first-or-clean
2026-12-20 11:07:13 +0800 boot_id=...1cb8... status=first-or-clean
2026-12-20 11:07:44 +0800 boot_id=...2776... status=unclean

$ tail -3 /var/log/m2091-health/heartbeat.log
2026-12-20 12:17:10 uptime=2233.22 load=0.59 0.39 0.84 mem_avail_total_mb=6258/7581 wifi=up ip=192.168.31.17/24 cpuidle=off ashmem_ref=0 waydroid=inactive quark=0
2026-12-20 12:17:41 uptime=2264.49 load=0.59 0.40 0.83 mem_avail_total_mb=6240/7581 wifi=up ip=192.168.31.17/24 cpuidle=off ashmem_ref=0 waydroid=inactive quark=0
2026-12-20 12:18:12 uptime=2295.79 load=0.67 0.44 0.83 mem_avail_total_mb=6252/7581 wifi=up ip=192.168.31.17/24 cpuidle=off ashmem_ref=0 waydroid=inactive quark=0
```

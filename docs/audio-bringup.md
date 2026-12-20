# m2091 / SM8250 音频 bring-up 现状（2026-12-20）

## 当前状态

- ADSP/remoteproc 已运行，`va_macro` 和 `vamacro` 控件已出现，声卡为 card0 `CS35L41`。
- 设备树已在 `&vamacro` 打开 VA macro，并补上：
  - 1.8 V mic bias 稳压器（TLMM GPIO135，高有效）`m2091_vreg_va_micbias`；
  - `dmic01_active` 与 LPI GPIO8/9 的 `m2091_dmic23_active`；
  - `q6afedai` 的 `VA_CODEC_DMA_TX_0`（`dai@110`）；
  - `sound` 的 `va-dai-link`（`VA Capture`）及 `VA DMIC0..3` -> `vdd-micb` 路由。
- 已验证：`DMIC0`/`DMIC1` 左声道能录入非零信号，`DMIC2`~`DMIC5` 当前静音。
- 曾出现过的 `q6asm_open_write failed` / `q6afe Unknown cmd 0x100f6` 是 PipeWire 探测播放/采集路径时的非致命错误，不影响录音输入源。

## 录音路由与持久化

开机服务 `m2091-mic-route.service`（`scripts/systemd/`）等待 `VA DMIC MUX0` 控件出现后执行：

```sh
amixer -c0 cset name='VA DEC0 MUX' VA_DMIC
amixer -c0 cset name='VA DMIC MUX0' DMIC0
amixer -c0 cset name='VA_AIF1_CAP Mixer DEC0' on
amixer -c0 cset name='MultiMedia1 Mixer VA_CODEC_DMA_TX_0' on
```

PipeWire 用户配置 `configs/pipewire/50-meizu-mic.conf` 暴露 ALSA capture source：

- `node.name = "meizu-mic"`，`node.description = "Meizu Mic"`；
- `api.alsa.path = "hw:0,0"`，`api.alsa.pcm.stream = capture`；
- WirePlumber 状态中 `default.configured.audio.source=meizu-mic`。

部署路径：

| 仓库文件 | 手机路径 |
| --- | --- |
| `scripts/boot/m2091-mic-route.sh` | `/usr/local/sbin/m2091-mic-route.sh` |
| `scripts/systemd/m2091-mic-route.service` | `/etc/systemd/system/m2091-mic-route.service` |
| `configs/pipewire/50-meizu-mic.conf` | `/home/tang/.config/pipewire/pipewire.conf.d/50-meizu-mic.conf` |

启用方式：`systemctl daemon-reload && systemctl enable --now m2091-mic-route.service`。

## 验证

- `wpctl status` 的 Sources 中 `Meizu Mic` 带 `*`，为默认输入源。
- 重启后服务自动 active，`pw-record --rate=48000 --channels=1 --format=s16` 可录到非零信号。
- 单声道 `DMIC0` 可用；如需立体声/其他麦克风，需另配 decimator 路由。

## 扬声器回放（2026-12-20 已打通）

硬件链路：ADSP/ADM → `PRI_MI2S_RX`（SD1 / gpio140）→ CS35L41 ×2（spi4.0/4.1）→ 扬声器。

遇到并解决的两个问题：

1. **MultiMedia1 被麦克风采集占用**：PipeWire 默认输出原为 `hw:0,0`（MultiMedia1），与 `VA_CODEC_DMA_TX_0` 采集冲突，回放时 q6asm 报 `Audio Client already active`，甚至触发 `snd_pcm_period_elapsed` 内核 Oops，把 DSP 卡死。现在由 `configs/wireplumber/51-meizu-audio.conf` 直接禁用整张 ALSA 卡在 WirePlumber 里的 ACP 探测，避免每次开机 ACP 逐个打开 MultiMedia1/2/3 产生 60 条 `q6asm_dai_prepare: stream reg failed -22` / `q6adm` 报错；真正的输出/输入由显式 PipeWire ALSA adapter 提供。
2. **PipeWire 以 8ch S24_LE 打开 `hw:0,1`，功放链路不出声**：直通 `aplay -D hw:0,1`（S16_LE 2ch）正常，但 PipeWire 协商为 8ch/S24_LE 后无声。现在由 `configs/alsa/asound.conf` 定义 `pcm.meizu_spk`（ALSA plug 强制转成 `S16_LE / 2ch / 48000`），并由 `configs/pipewire/50-meizu-spk.conf` 创建唯一的 `meizu-spk` sink（`api.alsa.path = "meizu_spk"`，2ch S16_LE 48000）；输入仍由 `configs/pipewire/50-meizu-mic.conf` 创建 `meizu-mic` source。

部署路径：

| 仓库文件 | 手机路径 |
| --- | --- |
| `configs/wireplumber/51-meizu-audio.conf` | `/home/tang/.config/wireplumber/wireplumber.conf.d/51-meizu-audio.conf` |
| `configs/pipewire/50-meizu-spk.conf` | `/home/tang/.config/pipewire/pipewire.conf.d/50-meizu-spk.conf` |
| `configs/pipewire/50-meizu-mic.conf` | `/home/tang/.config/pipewire/pipewire.conf.d/50-meizu-mic.conf` |
| `configs/alsa/asound.conf` | `/etc/asound.conf` |
| `scripts/boot/m2091-mic-route.sh`（已含回放路由与音量） | `/usr/local/sbin/m2091-mic-route.sh` |

验证：`wpctl status` 只有一个 Sink `meizu-spk` 和一个 Source `meizu-mic`，均为默认设备；零音量打开 sink 后 `dmesg` 不再新增 `q6asm`/`q6adm` 报错；浏览器外放和麦克风录音已分别实测可用。
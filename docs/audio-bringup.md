# m2091 / SM8250 音频 bring-up 现状（2026-12-18）

## 当前状态

- `/proc/asound/cards`：`--- no soundcards ---`。
- 启动日志：`platform 3370000.codec: deferred probe pending: va_macro: unable to get macro clock`。
- 已加载：`snd_soc_lpass_va_macro`、`snd_soc_lpass_macro_common`、`snd_soc_core` 等；`va_macro` 在 DT 中默认启用，但其 `clocks` 来自 `&q6afecc`（ADSP/q6afe），当前 ADSP 节点 `status = "disabled"`，所以拿不到 `macro` clock。
- 设备树中 `adsp`（`remoteproc@17300000`）、`rxmacro`、`txmacro`、`wsamacro`、`swr0/1/2` 均为 `disabled`；`sound` 节点存在但无可用 card。

## 固件

- 手机 `modem` 分区（`/dev/sde4`，vfat，只读挂载点 `/mnt/modem`）的 `image/adsp.mdt` + `adsp.b00..b18` 是 stock ADSP 固件，共约 17 MiB。
- 已复制到手机 `/lib/firmware/qcom/sm8250/`，未启用 ADSP，因此尚未被加载；复制本身不会发声。
- `dsp` 分区（`/dev/sde9`，ext4）只有 ADSP/CDSP/SDSP 动态库（`adsp/*.so.1` 等），不是 remoteproc firmware。

## Stock DT 线索

- Stock 使用 Bolero：`qcom,bolero-codec`（rx/tx/wsa/va macros + SoundWire），`qcom,sm8250-asoc-snd-meizu-id0` 机器驱动。
- 外放/听筒功放是两颗 **CS35L41**，挂在 `qupv3_se4_spi: spi@990000`（cs35l41@0/@1），SPI 控制；mainline 配置里 `CONFIG_SND_SOC_CS35L41_SPI` 目前未启用。
- Stock DT 里能看到 `wcd938x_reset_*` pinctrl，但未发现独立的 WCD938x codec 节点；需要进一步确认实际音频拓扑后再接机器驱动。

## 下一步（需修改 DTB 并重启，尚未执行）

1. 在 `dts/sm8250-meizu-m2091.dts` 启用 `&adsp`（`firmware-name = "qcom/sm8250/adsp.mdt"`）及 LPASS macro/SoundWire 所需节点，重新编译 DTB。
2. 重新打包 recovery image 并写入 `recovery` 分区前，先保留当前 `/dev/sda13` 备份；改完后重启验证 ADSP/rproc 与 `va_macro`。
3. 再补 CS35L41 SPI 驱动/模块和机器驱动；所有测试前先把输出音量和功放静音，最多最小声。
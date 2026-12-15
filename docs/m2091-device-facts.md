# Meizu 17 Pro (m2091) — sanitized Android probe findings

Collected read-only over wireless adb + Magisk `su` on 2026-12-16. No partition was written, erased, or reformatted. Raw probe output is intentionally **not** committed because `/proc/cmdline` contains device serial / IMEI / MEID fields.

## OS / root / bootloader

- `ro.product.device=meizu17Pro`, `ro.product.model=meizu 17 Pro`, `ro.product.name=meizu_17Pro_N_CN`
- Android 11, Flyme `9.3.1.1A`
- `ro.board.platform=kona` (SM8250)
- `ro.boot.slot_suffix` and `ro.boot.slot` are empty → **A-only single slot**
- Bootloader unlocked: `ro.boot.verifiedbootstate=orange`, `ro.boot.flash.locked=0`, `ro.boot.vbmeta.device_state=unlocked`
- Root: Magisk `su` works (`su -c id` → `uid=0(root)`); adbd shell itself is uid 2000
- Dedicated 64 MiB `recovery` partition exists → **Branch A** (`recovery` + custom initramfs clearing BCB)

## Partition layout (sanitized)

| Partition | Size | Filesystem / mount | Note |
|---|---:|---|---|
| `boot` | 260.00 MiB | raw Android boot image | untouched Android boot |
| `recovery` | 64.00 MiB | raw Android boot image | mainline kernel + initramfs target |
| `dtbo` | 24.00 MiB | raw | panel / touch DTBO source |
| `vbmeta` | 64 KiB | raw | AVB metadata |
| `vbmeta_system` | 64.00 MiB | raw | system AVB metadata |
| `misc` | 1.00 MiB | raw | BCB (`boot-recovery`) |
| `persist` | 32 MiB | raw | sensors / Wi-Fi / BT calibration — back up only |
| `cache` | 512.00 MiB | ext4, mounted `/cache` | ~496 MiB free (1% used); not currently unmounted/idle |
| `custom` | 1.00 GiB | ext4, mounted `/vendor/custom` | ~951 MiB free (5% used); not currently unmounted/idle |
| `metadata` | 16 MiB | ext4 | encryption/metadata — off-limits |
| `vm-system` | 128 MiB | raw | vendor VM partition; purpose TBD |
| `vm-linux` | 32 MiB | raw | vendor VM partition; purpose TBD |
| `super` | 5.30 GiB | raw | dynamic partition container — off-limits |
| `userdata` | 105.23 GiB | f2fs | **strictly off-limits** |

`super` dynamic logical partitions reported by mapper:

- `system` (`dm-0`): 4.00 GiB
- `vendor` (`dm-1`): 828.88 MiB
- `system_ext` (`dm-2`): 438.67 MiB
- `product`: not mapped / absent on this device
- `userdata` (`dm-6`): 105.23 GiB

## Kernel command line / display

- `msm_drm.dsi_display0=qcom,mdss_dsi_meizu_amoled_cmd:`
- `dis_id=0AB500`
- `androidboot.dtbo_idx=7`, `androidboot.dtb_idx=2`
- `androidboot.bootdevice=1d84000.ufshc`, `androidboot.fstab_suffix=default`
- DSI: `ae94000.qcom,mdss_dsi_ctrl0`, `ae94400.qcom,mdss_dsi_phy0`
- Panel DT node: `/sys/firmware/devicetree/base/soc/qcom,mdss_mdp@ae00000/qcom,mdss_dsi_meizu_amoled_cmd`
- Connector `card0-DSI-1`: connected/enabled; modes `1080x2340` at 90 / 120 / 60 Hz (`cmd` mode); density 440; HDR types 2/3/4
- dmesg: `Successfully bind display panel 'qcom,mdss_dsi_meizu_amoled_cmd'`

## Touch / keys / input

- Main touch: Synaptics `synaptics_dsx_i2c`
  - I2C bus 5, address `0x20` (`5-0020`)
  - DT node `/sys/firmware/devicetree/base/soc/i2c@a94000/synaptics_dsx@20`, `compatible = "synaptics,dsx-i2c"`
  - input `main_touch`, `/dev/input/event4`, `synaptics_dsx/touch_input`; ABS_X 0–1079, ABS_Y 0–2340, 10 MT slots, pressure 0–127
  - DT hints: `synaptics,irq-gpio`, `synaptics,reset-gpio`, `synaptics,pwr-reg-name`, `synaptics,bus-reg-name`; dmesg IRQ `irq/534-main_to`
- `gpio-keys`: `/dev/input/event3`, `KEY_VOLUMEUP`
- `qpnp_pon`: `/dev/input/event0`, `KEY_VOLUMEDOWN` + `KEY_POWER`
- Other nodes: `/dev/input/event1` `uinput-goodix` (fingerprint related), `event2` `qti-haptics`, `event5` `ndt`
- USB controller from cmdline: `a600000.dwc3`

## Verified local backup (not committed)

- Path: `backups/m2091-20261216-035727/`
- Partitions: `boot`, `dtbo`, `vbmeta`, `vbmeta_system`, `misc`, `recovery`, `persist` (7 total, 445.06 MiB)
- Every file length + host SHA-256 matched the device-side SHA-256; `shasum -a 256 -c SHA256SUMS` → all `OK`.
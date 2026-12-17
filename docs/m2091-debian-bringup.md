# m2091 Debian 13 bring-up (touch / panel / FG / SMB5 / power key)

Validated on 2026-12-17. Kernel: Linux 7.3.8-dirty (m2091).

## Touch: Synaptics S3706B (i2c13 0x20, rmi4)

- GPI DMA: `qcom,sm8250-gpi-dma` needs `ee_offset = 0x6000` (`drivers/dma/qcom/gpi.c`).
- Regulators: touch `vio-supply = <&vreg_l1c_1p8>` (RPMh LDO L1C), `vdd-supply = <&vreg_l13a_ts_3p0>`; fixed placeholder removed.
- Reset: `reset-gpios = <&tlmm 62 GPIO_ACTIVE_LOW>`; `drivers/input/rmi4/rmi_i2c.c` probe asserts reset for 10 ms (active low), releases it, then waits `syna,reset-delay-ms` (100 ms).
- Result: `/dev/input/event2`, Xorg libinput identifies it as touchscreen; `xev` shows ButtonPress/ButtonRelease and coordinates; tapping an xmessage button dismisses the window.

## Panel: Meizu m2091 AMOLED

- Source: `panel-driver/panel-meizu-m2091.c` (also in patch 0004).
- Linux 7.3.8 API: `devm_drm_panel_alloc()`, `dsi->host->ops->transfer()`.
- `meizu_panel_enable()` calls `meizu_bl_update(ctx->bl)` after sending on_cmds to restore brightness.
- `meizu_bl_update()` converts the positive byte count returned by `mipi_dsi_dcs_write()` to 0, otherwise sysfs `brightness` writes fail with EIO.

## Fuel gauge FG gen4 / bypass charging SMB5

- `power-driver/qcom_fg_gen4.c`, `power-driver/qcom_smb5.c` (patch 0004).
- SMB5 exposes `charge_behaviour`: `auto` / `inhibit-charge` (bypass charging).
- Known issue: FG temperature reads 0 (the 0x4150/0x4151 registers are wrong; use SRAM BATT_TEMP_WORD or RRADC 0x4288/0x4289).
- Charge limit service: `scripts/systemd/m2091-batt-limit.service` runs `m2091-batt-bypass.sh limit 80` at boot: at >=80% with USB online it sets `inhibit-charge`; at <=77% it restores `auto`. Note sysfs `charge_behaviour` reads back as a selector list (`[auto] inhibit-charge` or `auto [inhibit-charge]`); the script parses the bracketed active value.

## Power key blank / wake

- XFCE shortcut: `~/.config/xfce4/xfconf/xfce-perchannel-xml/xfce4-keyboard-shortcuts.xml` maps `XF86PowerOff` to `/usr/local/bin/m2091-powerkey.sh`.
- `/etc/systemd/logind.conf.d/10-m2091-powerkey.conf`: `HandlePowerKey=ignore`.
- Script: `scripts/m2091-powerkey.sh`. It avoids DRM DPMS (on this MSM DPU command-mode setup `xset dpms force on` logs `dpu_encoder_phys_cmd_ctl_start_irq` timeout and leaves the screen black). Instead it toggles the backlight directly: on blank, save current brightness and write 0; on the next press, restore the saved value.
- Permissions: `scripts/udev/99-backlight-perms.rules` sets `/sys/class/backlight/meizu-m2091-backlight/brightness` to `root:video 664`.
- Deployed paths: `/usr/local/bin/m2091-powerkey.sh`, `/etc/udev/rules.d/99-backlight-perms.rules`.

## Deployment notes

- On the phone `/usr` (including `/lib` and `/home`) is f2fs on `/dev/sda24`; run `sync` after modifying modules or scripts.
- The phone's `systemctl reboot` acts like power-off; use the phone's power key to cycle it.
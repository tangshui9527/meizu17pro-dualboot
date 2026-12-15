# Meizu 17 Pro mainline Linux porting notes

## Difficulty profile

SM8250 is one of the best-supported modern Qualcomm SoCs in mainline Linux (`qcom/sm8250.dtsi`), but Meizu 17 Pro (m2091) has no known community mainline DTS. The practical difficulty is split:

| Area | Difficulty | Notes |
|---|---|---|
| Kernel boot + USB networking | Low | Reuse SM8250 platform pieces; reference RB5, OnePlus 8T (`sm8250-oneplus-kebab`), Xiaomi Mi 10 (`sm8250-xiaomi-umi`). Memory layout and USB gadget are the first bring-up targets. |
| DSI panel + touchscreen | Medium | Custom 120Hz AMOLED panel and touch controller need vendor DT / `dtbo` extraction: regulators, reset GPIOs, `qcom,mdss-dsi-on-command`, I2C/SPI address and IRQ. |
| Wi-Fi / Bluetooth / GPU / audio | Medium–High | WCN3998 / QCA6390 firmware from vendor/modem partitions for `ath11k`; Adreno 650 via Freedreno; audio routing via SLIMbus/SoundWire is tedious. |
| Modem calls / camera | Very high / effectively out of scope | Not required for a portable Linux compute node. |
| Bootloader / recovery safety | Gate | Unlocked bootloader is the hard prerequisite. Keep a verified Phase 2 backup offline; use `pstore`/`ramoops` or USB gadget logs for early kernel crashes. |

## Recommended bring-up order

1. Read-only probe + full boot-chain backup (this repo, phases 1–2).
2. Confirm bootloader unlock state, slot layout, `recovery` architecture, panel/touch identities.
3. Build a minimal SM8250 mainline kernel with a conservative m2091 DTS; boot headless and expose USB ECM/RNDIS for SSH.
4. Add DSI panel + touch only after headless boot is stable.
5. Add Wi-Fi/BT firmware, Freedreno, and audio routing incrementally.

## Guardrails

- Never use or format `userdata` as Linux storage.
- Prefer an inactive slot or a dedicated non-encrypted partition only after its role is confirmed from device output.
- Any BCB clear / key routing logic must be idempotent and fail-safe back to Android.
- Do not produce a flashable boot image before the real probe report is reviewed.
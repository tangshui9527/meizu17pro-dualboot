#!/bin/sh
# Configure Meizu m2091 VA DMIC0 capture path after the sound card appears.
# The VA macro DAPM route is otherwise left disconnected, so recording is silent.
set -u
i=0
while [ "$i" -lt 150 ]; do
    if amixer -c0 cget name='VA DMIC MUX0' >/dev/null 2>&1; then
        break
    fi
    i=$((i + 1))
    sleep 0.2
done

amixer -c0 cset name='VA DEC0 MUX' VA_DMIC >/dev/null 2>&1 || true
amixer -c0 cset name='VA DMIC MUX0' DMIC0 >/dev/null 2>&1 || true
amixer -c0 cset name='VA_AIF1_CAP Mixer DEC0' on >/dev/null 2>&1 || true
amixer -c0 cset name='MultiMedia1 Mixer VA_CODEC_DMA_TX_0' on >/dev/null 2>&1 || true

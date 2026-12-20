#!/bin/sh
# Configure Meizu m2091 VA DMIC0 capture path and speaker playback routing.
# The VA macro DAPM route is otherwise left disconnected, so recording is silent.
# For playback, keep MultiMedia1 (shared with capture) off and route the PRI MI2S
# RX path through MultiMedia2 (hw:0,1), which avoids the q6asm stream conflict.
set -u
i=0
while [ "$i" -lt 150 ]; do
    if amixer -c0 cget name='VA DMIC MUX0' >/dev/null 2>&1; then
        break
    fi
    i=$((i + 1))
    sleep 0.2
done

if ! amixer -c0 cget name='VA DMIC MUX0' >/dev/null 2>&1; then
    echo "m2091-mic-route: VA DMIC MUX0 control not found after wait" >&2
    exit 1
fi

echo "m2091-mic-route: configuring VA DMIC0 capture and MultiMedia2 playback"
# Capture: VA DMIC0 -> VA codec -> MultiMedia1
amixer -c0 cset name='VA DEC0 MUX' VA_DMIC >/dev/null 2>&1 || true
amixer -c0 cset name='VA DMIC MUX0' DMIC0 >/dev/null 2>&1 || true
amixer -c0 cset name='VA_AIF1_CAP Mixer DEC0' on >/dev/null 2>&1 || true
amixer -c0 cset name='MultiMedia1 Mixer VA_CODEC_DMA_TX_0' on >/dev/null 2>&1 || true

# Playback: PRI MI2S RX -> CS35L41 x2 via MultiMedia2 only
amixer -c0 cset name='PRI_MI2S_RX Audio Mixer MultiMedia1' off >/dev/null 2>&1 || true
amixer -c0 cset name='PRI_MI2S_RX Audio Mixer MultiMedia2' on >/dev/null 2>&1 || true
amixer -c0 cset name='SpeakerLeft Digital PCM Volume' 760 >/dev/null 2>&1 || true
amixer -c0 cset name='SpeakerRight Digital PCM Volume' 760 >/dev/null 2>&1 || true
amixer -c0 cset name='SpeakerLeft Analog PCM Volume' 4 >/dev/null 2>&1 || true
amixer -c0 cset name='SpeakerRight Analog PCM Volume' 4 >/dev/null 2>&1 || true
alsactl store >/dev/null 2>&1 || true
echo "m2091-mic-route: routing applied and ALSA state stored"
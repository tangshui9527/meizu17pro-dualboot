#!/bin/sh
# Initialize Meizu 17 Pro CS35L41 mixer state after the sound card appears.
for i in $(seq 1 100); do
    if grep -q "CS35L41" /proc/asound/cards 2>/dev/null; then
        break
    fi
    sleep 0.1
done
if ! grep -q "CS35L41" /proc/asound/cards 2>/dev/null; then
    echo "m2091-audio-init: CS35L41 card not found after wait" >&2
    exit 0
fi
echo "m2091-audio-init: applying CS35L41 mixer defaults"
# Route MultiMedia1 (PCM device 0) to Primary MI2S playback.
for fe in 1 2 3; do
    amixer -c 0 sset "PRI_MI2S_RX Audio Mixer MultiMedia${fe}" on >/dev/null 2>&1 || true
done
# Moderate default output volume for both speaker amps.
amixer -c 0 sset "SpeakerLeft Digital PCM" 760 >/dev/null 2>&1 || true
amixer -c 0 sset "SpeakerRight Digital PCM" 760 >/dev/null 2>&1 || true
amixer -c 0 sset "SpeakerLeft Analog PCM" 4 >/dev/null 2>&1 || true
amixer -c 0 sset "SpeakerRight Analog PCM" 4 >/dev/null 2>&1 || true
echo "m2091-audio-init: mixer defaults applied"
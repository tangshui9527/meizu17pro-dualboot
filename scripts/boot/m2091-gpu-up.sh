#!/bin/sh
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

# m2091 boot-once safety guard for the GPU zap-shader experiment: if the
# previous boot started loading msm but never completed this service (e.g.
# TZ hung in PAS auth_and_reset and the watchdog reset the phone), skip msm
# on this boot so WiFi/SSH come up and the image can be rolled back.
MARKER=/etc/m2091-zap-try
if [ -e "$MARKER" ]; then
  echo "m2091-gpu-up: previous GPU/zap attempt did not complete; skipping msm load (remove $MARKER to retry)" >&2
  exit 0
fi
touch "$MARKER" || true
sync

# Prefer a single DRM device (Adreno GPU + DPU display) so Xorg glamor can
# share GEM buffers with the DSI panel.  Fall back to separate DRM devices
# only if the combined probe does not expose a DSI connector.
modprobe panel_meizu_m2091 2>/dev/null || true
modprobe msm 2>/dev/null || true
i=0
while [ "$i" -lt 40 ]; do
  ls /sys/class/drm/card*-DSI-1 >/dev/null 2>&1 && break
  sleep 0.25
  i=$((i+1))
done
if ! ls /sys/class/drm/card*-DSI-1 >/dev/null 2>&1; then
  echo "m2091-gpu-up: combined DRM card did not expose DSI-1, falling back" >&2
  modprobe -r panel_meizu_m2091 2>/dev/null || true
  modprobe -r msm 2>/dev/null || true
  modprobe msm separate_gpu_kms=1 2>/dev/null || true
  modprobe panel_meizu_m2091 2>/dev/null || true
  i=0
  while [ "$i" -lt 40 ]; do
    ls /sys/class/drm/card*-DSI-1 >/dev/null 2>&1 && break
    sleep 0.25
    i=$((i+1))
  done
fi
# Ensure /dev/dri/renderD128 is a real char device.  If a stale regular file
# is present (seen once after an unclean boot), devtmpfs cannot recreate it.
if [ -r /sys/class/drm/renderD128/dev ]; then
  dev=$(cat /sys/class/drm/renderD128/dev)
  maj=${dev%%:*}; min=${dev##*:}
  if [ ! -c /dev/dri/renderD128 ]; then
    rm -f /dev/dri/renderD128
    mknod /dev/dri/renderD128 c "$maj" "$min" || true
  fi
  chmod 666 /dev/dri/renderD128 2>/dev/null || true
fi
echo "m2091-gpu-up: separate_gpu_kms=$(cat /sys/module/msm/parameters/separate_gpu_kms 2>/dev/null)"
ls -l /dev/dri || true
ls -d /sys/class/drm/card*-DSI-1 2>/dev/null || true

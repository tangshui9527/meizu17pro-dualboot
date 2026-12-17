#!/bin/sh
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
modprobe msm separate_gpu_kms=1 || modprobe msm
i=0
while [ "$i" -lt 80 ]; do
  [ -e /dev/dri/card0 ] && break
  sleep 0.25
  i=$((i+1))
done
ls -l /dev/dri || true
test -e /dev/dri/card0

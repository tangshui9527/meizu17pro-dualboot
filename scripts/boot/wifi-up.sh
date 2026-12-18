#!/bin/bash
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
modprobe pwrseq-qcom-wcn
modprobe pci-pwrctrl-pwrseq
modprobe phy-qcom-qmp-pcie
sleep 2
modprobe ath11k_pci
for i in $(seq 1 40); do
  [ -d /sys/class/net/wlp1s0 ] && break
  sleep 1
done
if [ -d /sys/class/net/wlp1s0 ]; then
  ip link set wlp1s0 down
  ip link set wlp1s0 address 90:f0:52:a9:5e:af
  ip link set wlp1s0 up
  iw dev wlp1s0 set power_save off
  wpa_supplicant -B -i wlp1s0 -c /etc/wpa-yyds.conf -D nl80211
  sleep 4
  dhclient -1 wlp1s0
  # PM8xxx RTC writes are rejected by the SPMI arbiter on this board, so
  # fake-hwclock is the primary time store.  Once NTP succeeds, persist the
  # wall clock immediately and keep trying the hardware RTC as best effort.
  ntpdate -u ntp.aliyun.com >/dev/null 2>&1 || ntpdate -u pool.ntp.org >/dev/null 2>&1
  fake-hwclock save >/dev/null 2>&1 || true
  hwclock --systohc --utc >/dev/null 2>&1 || true
fi

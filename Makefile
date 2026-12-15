SHELL := /bin/sh

SCRIPTS := \
	scripts/m2091_probe.sh \
	scripts/backup_m2091.sh \
	scripts/build-initramfs.sh \
	scripts/build-rootfs.sh \
	scripts/rootfs-debian-inner.sh \
	scripts/build-kernel-m2091.sh

.PHONY: all check syntax safety-check

all: check

check: syntax safety-check

syntax:
	@for s in $(SCRIPTS); do sh -n "$$s" || exit 1; done
	@echo "Shell syntax check: OK"

safety-check:
	@if grep -nE 'fastboot[[:space:]]+(flash|erase|format)|mkfs(\.| )|wipe[[:space:]]+(data|cache)|erase[[:space:]]+userdata' $(SCRIPTS); then \
		echo "Forbidden destructive command token found in scripts"; exit 1; \
	fi
	@if grep -nE '(/dev/block/by-name/userdata|of=/dev/block)' $(SCRIPTS); then \
		echo "Forbidden write target or userdata access found in scripts"; exit 1; \
	fi
	@if grep -nE 'of=/dev/(sd|loop|mmcblk|block)' $(SCRIPTS); then \
		echo "Forbidden direct block-device write found in host scripts"; exit 1; \
	fi
	@echo "Safety static check: OK"
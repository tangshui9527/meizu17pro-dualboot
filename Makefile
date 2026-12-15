SHELL := /bin/sh

.PHONY: all check syntax safety-check

all: check

check: syntax safety-check

syntax:
	sh -n scripts/m2091_probe.sh
	sh -n scripts/backup_m2091.sh
	@echo "Shell syntax check: OK"

safety-check:
	@if grep -nE 'fastboot[[:space:]]+(flash|erase|format)|mkfs(\.| )|wipe[[:space:]]+(data|cache)|erase[[:space:]]+userdata' scripts/m2091_probe.sh scripts/backup_m2091.sh; then \
		echo "Forbidden destructive command token found in scripts"; exit 1; \
	fi
	@if grep -nE '(/dev/block/by-name/userdata|of=/dev/block)' scripts/m2091_probe.sh scripts/backup_m2091.sh; then \
		echo "Forbidden write target or userdata access found in scripts"; exit 1; \
	fi
	@echo "Safety static check: OK"
#!/bin/bash
exec 3>/dev/watchdog0
while true; do printf 1 >&3; sleep 3; done

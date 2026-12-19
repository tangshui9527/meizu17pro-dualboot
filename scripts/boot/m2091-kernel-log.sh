#!/usr/bin/env python3
# Persist kernel log to disk with O_SYNC so a hard hang/reset keeps the last lines.
import os
import subprocess
import time

LOG = "/var/log/m2091-health/kernel-live.log"
MAX = 2 * 1024 * 1024

os.makedirs("/var/log/m2091-health", exist_ok=True)

def open_log():
    if os.path.exists(LOG) and os.path.getsize(LOG) > MAX:
        os.replace(LOG, LOG + ".1")
    return os.open(LOG, os.O_WRONLY | os.O_CREAT | os.O_APPEND | os.O_SYNC, 0o644)

while True:
    fd = open_log()
    try:
        p = subprocess.Popen(["dmesg", "-w"], stdout=subprocess.PIPE, text=True,
                             errors="replace", bufsize=1)
        for line in p.stdout:
            os.write(fd, line.encode("utf-8", "replace"))
            if os.fstat(fd).st_size > MAX:
                os.close(fd)
                os.replace(LOG, LOG + ".1")
                fd = os.open(LOG, os.O_WRONLY | os.O_CREAT | os.O_APPEND | os.O_SYNC, 0o644)
    except Exception:
        pass
    finally:
        try:
            os.close(fd)
        except OSError:
            pass
    time.sleep(1)

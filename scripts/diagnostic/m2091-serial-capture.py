#!/usr/bin/env python3
import os, glob, time, select, datetime, termios, sys
LOG='/Users/tangshui/test/meizu17pro-dualboot/logs/m2091-watch/serial-console.log'
os.makedirs(os.path.dirname(LOG), exist_ok=True)
fd=None; dev=None
def logmsg(s):
    with open(LOG,'ab') as f:
        f.write(s.encode('utf-8','replace')); f.flush(); os.fsync(f.fileno())
logmsg(f"\n=== serial-capture start {datetime.datetime.now().isoformat()} ===\n")
while True:
    if fd is None:
        devs=sorted(glob.glob('/dev/cu.usbmodemm2091_*'))
        if not devs:
            time.sleep(0.5); continue
        dev=devs[0]
        try:
            fd=os.open(dev, os.O_RDONLY|os.O_NONBLOCK|os.O_NOCTTY)
            attrs=termios.tcgetattr(fd)
            # raw 115200 8N1
            attrs[0]=0; attrs[1]=0
            attrs[2]=termios.CS8|termios.CREAD|termios.CLOCAL
            attrs[3]=0
            attrs[4]=termios.B115200; attrs[5]=termios.B115200
            termios.tcsetattr(fd, termios.TCSANOW, attrs)
            logmsg(f"\n=== opened {dev} {datetime.datetime.now().isoformat()} ===\n")
        except Exception as e:
            logmsg(f"\n=== open err {dev} {e} ===\n")
            try: os.close(fd)
            except Exception: pass
            fd=None; time.sleep(0.5); continue
    try:
        r,_,_=select.select([fd],[],[],0.5)
        if r:
            data=os.read(fd,65536)
            if not data:
                raise OSError('EOF')
            with open(LOG,'ab') as f:
                f.write(data); f.flush(); os.fsync(f.fileno())
    except Exception as e:
        logmsg(f"\n=== serial read err {e} {datetime.datetime.now().isoformat()} ===\n")
        try: os.close(fd)
        except Exception: pass
        fd=None; time.sleep(0.5)

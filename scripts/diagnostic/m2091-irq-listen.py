#!/usr/bin/env python3
import socket, os, datetime, threading
LOG='/Users/tangshui/test/meizu17pro-dualboot/logs/m2091-watch/irq-watch.log'
os.makedirs(os.path.dirname(LOG), exist_ok=True)
lock=threading.Lock()
def log(b):
    with lock:
        with open(LOG,'ab') as f:
            f.write(b); f.flush(); os.fsync(f.fileno())
def handle(c,a):
    log(f"\n=== conn {a} {datetime.datetime.now().isoformat()} ===\n".encode())
    c.settimeout(10)
    try:
        while True:
            try: data=c.recv(65536)
            except socket.timeout: continue
            if not data: break
            log(data)
    except Exception as e:
        log(f"\n=== conn err {a} {e} ===\n".encode())
    finally:
        c.close()
        log(f"\n=== closed {a} {datetime.datetime.now().isoformat()} ===\n".encode())
s=socket.socket(); s.setsockopt(socket.SOL_SOCKET,socket.SO_REUSEADDR,1)
s.bind(('0.0.0.0',23458)); s.listen(50)
log(f"\n=== irq-listen start {datetime.datetime.now().isoformat()} ===\n".encode())
while True:
    c,a=s.accept()
    threading.Thread(target=handle,args=(c,a),daemon=True).start()

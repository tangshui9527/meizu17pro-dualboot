#!/usr/bin/env python3
import os, re, time, glob, socket, threading, queue, select, sys, fcntl

CPU = int(sys.argv[1]) if len(sys.argv) > 1 else 0
HOSTS = [("172.16.42.2", 23458), ("192.168.31.88", 23458)]
TTY = "/dev/ttyGS0"
LOCAL_LOG = "/var/tmp/m2091-irqwatch-local.log"
LOCAL_LOG_MAX = 32 * 1024 * 1024
q = queue.Queue(maxsize=30000)
sq = queue.Queue(maxsize=500)
peer_q = queue.Queue(maxsize=100)
KW = ('rcu', 'stall', 'watchdog', 'nmi', 'lockup', 'bug:', 'oops', 'panic',
      'call trace', 'ath11k', 'iommu', 'drm', 'binder', 'out of memory', 'hung')
tty_fd = None
tty_lock_fd = None

def pin():
    try: os.sched_setaffinity(0, {CPU})
    except Exception: pass
    try:
        import ctypes
        ctypes.CDLL("libc.so.6").mlockall(1)  # MCL_CURRENT only
    except Exception: pass

def init_tty():
    global tty_fd, tty_lock_fd
    try:
        tty_fd = os.open(TTY, os.O_WRONLY | os.O_NONBLOCK | os.O_NOCTTY)
    except Exception:
        tty_fd = None
    try:
        tty_lock_fd = os.open("/run/m2091-tty.lock", os.O_CREAT | os.O_RDWR, 0o666)
    except Exception:
        tty_lock_fd = None

def serial_write(data):
    if tty_fd is None: return
    try:
        if tty_lock_fd is not None:
            fcntl.flock(tty_lock_fd, fcntl.LOCK_EX)
        b = data.encode('utf-8', 'replace') if isinstance(data, str) else data
        off = 0; end = time.time() + 30
        while off < len(b) and time.time() < end:
            try:
                n = os.write(tty_fd, b[off:off+4096])
                if n > 0: off += n
                else: time.sleep(0.01)
            except BlockingIOError:
                time.sleep(0.01)
            except OSError:
                break
    except Exception:
        pass
    finally:
        if tty_lock_fd is not None:
            try: fcntl.flock(tty_lock_fd, fcntl.LOCK_UN)
            except Exception: pass

def sender():
    sock = None
    while True:
        item = q.get()
        if isinstance(item, tuple):
            data, ser = item
        else:
            data, ser = item, False
        if isinstance(data, str): data = data.encode('utf-8', 'replace')
        if sock is None:
            for addr in HOSTS:
                try:
                    s = socket.create_connection(addr, timeout=0.5)
                    s.settimeout(2.0)
                    sock = s; break
                except Exception:
                    pass
        if sock is not None:
            try: sock.sendall(data)
            except Exception:
                try: sock.close()
                except Exception: pass
                sock = None

def local_log(s):
    try:
        if not (s.lstrip().startswith('###') or s.lstrip().startswith('===') or s.lstrip().startswith('KMSG') or 'PEERSTALL' in s or 'STALLDUMP' in s or 'PRETRIGGER' in s):
            return
        try:
            if os.path.getsize(LOCAL_LOG) > LOCAL_LOG_MAX:
                os.replace(LOCAL_LOG, LOCAL_LOG + ".1")
        except OSError:
            pass
        fd = os.open(LOCAL_LOG, os.O_WRONLY | os.O_CREAT | os.O_APPEND, 0o644)
        try:
            os.write(fd, s.encode('utf-8', 'replace'))
            os.fsync(fd)
        finally:
            os.close(fd)
    except Exception:
        pass

def enqueue(s, ser=False):
    local_log(s)
    try: q.put_nowait((s, False))
    except queue.Full: pass
    if ser:
        try: sq.put_nowait(s)
        except queue.Full: pass

def ser_worker():
    while True:
        s = sq.get()
        b = s.encode('utf-8', 'replace') if isinstance(s, str) else s
        if len(b) > 12000:
            b = b[:12000] + b"\n...[serial truncated]\n"
        serial_write(b)

def serial_hb():
    if tty_fd is None: return
    try:
        if tty_lock_fd is not None:
            fcntl.flock(tty_lock_fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        msg = f"SHB cpu={CPU} up={read_file('/proc/uptime').strip().split()[0]}\n".encode()
        os.write(tty_fd, msg)
    except Exception:
        pass
    finally:
        if tty_lock_fd is not None:
            try: fcntl.flock(tty_lock_fd, fcntl.LOCK_UN)
            except Exception: pass

HB_DIR = '/dev/shm'
hb_fd = None
def hb_path(c): return f'{HB_DIR}/m2091-hb-{c}'

def init_hb():
    global hb_fd
    try:
        hb_fd = os.open(hb_path(CPU), os.O_CREAT | os.O_RDWR, 0o644)
        os.pwrite(hb_fd, f"{time.monotonic():12.3f}".encode(), 0)
    except Exception:
        hb_fd = None

def touch_hb():
    if hb_fd is None: return
    try: os.pwrite(hb_fd, f"{time.monotonic():12.3f}".encode(), 0)
    except Exception: pass

def read_file(path):
    try:
        with open(path, 'r', errors='replace') as f: return f.read()
    except Exception as e: return f"ERR {e}\n"

def try_lock(name):
    try:
        fd = os.open('/dev/shm/' + name, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o666)
        os.write(fd, str(time.time()).encode()); os.close(fd); return True
    except Exception:
        return False

def peer_worker():
    while True:
        c, age = peer_q.get()
        try:
            enqueue(f"\n### PEERSTALL detected_by=cpu{CPU} target=cpu{c} age={age:.2f} up={read_file('/proc/uptime').strip()}\n", ser=True)
            dump_irqstack(c, ser=True); dump_tasks(c, ser=False)
            enqueue(f"\n### VMCHECK uptime={read_file('/proc/uptime').strip()}\n{read_file('/proc/m2091_vmcheck')}\n")
            enqueue("\n### INTERRUPTS\n" + read_file('/proc/interrupts'))
        except Exception as e:
            enqueue(f"\n### PEERERR target=cpu{c}: {e}\n", ser=True)

def hb_thread():
    try:
        os.sched_setscheduler(0, os.SCHED_FIFO, os.sched_param(5))
    except Exception:
        pass
    start = time.monotonic()
    while True:
        touch_hb()
        now = time.monotonic()
        if now - start >= 8:
            for c in range(8):
                if c == CPU: continue
                try:
                    val = float(open(hb_path(c)).read().strip())
                    age = now - val
                except FileNotFoundError:
                    # No irqwatch instance is running on that CPU; don't treat
                    # a missing heartbeat file as a hung CPU.
                    continue
                except Exception:
                    age = 9999.0
                if age < 3.0: continue
                key = f'{c}-{int(now // 30)}'
                if not try_lock(f'm2091-peer-{key}'): continue
                try: peer_q.put_nowait((c, age))
                except queue.Full: pass
        time.sleep(0.1)

def dump_irqstack(cpu, ser=True):
    try:
        fd = os.open('/proc/m2091_irqstack', os.O_RDWR)
        try:
            os.write(fd, str(cpu).encode())
            chunks = []
            while True:
                b = os.read(fd, 65536)
                if not b: break
                chunks.append(b)
        finally: os.close(fd)
        txt = b''.join(chunks).decode('utf-8', 'replace')
        enqueue(f"\n### IRQSTACK cpu={cpu} uptime={read_file('/proc/uptime').strip()}\n{txt}\n", ser=ser)
    except Exception as e:
        enqueue(f"\n### IRQSTACKERR cpu={cpu}: {e}\n", ser=ser)

def dump_vmcheck():
    enqueue(f"\n### VMCHECK uptime={read_file('/proc/uptime').strip()}\n{read_file('/proc/m2091_vmcheck')}\n", ser=True)

def dump_irqinfo():
    enqueue("\n### INTERRUPTS\n" + read_file('/proc/interrupts'), ser=True)
    enqueue("\n### SOFTIRQS\n" + read_file('/proc/softirqs'), ser=True)

def find_tasks_on_cpu(cpu):
    out = []
    for p in glob.glob('/proc/[0-9]*/task/[0-9]*/stat'):
        try:
            s = open(p).read(); r = s.rfind(')'); rest = s[r+2:].split()
            if rest[0] == 'R' and int(rest[36]) == cpu:
                parts = p.split('/'); pid = parts[2]; tid = parts[4]
                comm = open(f'/proc/{pid}/task/{tid}/comm').read().strip()
                out.append((int(pid), int(tid), comm))
        except Exception: pass
    return out

def dump_tasks(cpu, ser=True):
    try:
        ts = find_tasks_on_cpu(cpu)
        enqueue(f"\n### RTASKS cpu={cpu} count={len(ts)} {ts[:20]}\n", ser=ser)
        seen = set()
        for pid, tid, comm in ts[:8]:
            if comm in seen: continue
            seen.add(comm)
            try:
                fd = os.open('/proc/m2091_stackdump', os.O_RDWR)
                try:
                    os.write(fd, str(tid).encode()); chunks = []
                    while True:
                        b = os.read(fd, 65536)
                        if not b: break
                        chunks.append(b)
                finally: os.close(fd)
                enqueue(f"\n### TASKSTACK tid={tid} pid={pid} comm={comm} cpu={cpu}\n" + b''.join(chunks).decode('utf-8', 'replace'), ser=ser)
            except Exception as e:
                enqueue(f"TASKSTACKERR {tid} {comm}: {e}\n", ser=ser)
    except Exception as e:
        enqueue(f"RTASKSERR {e}\n", ser=ser)

def do_pretrigger(payload, key):
    if not try_lock('m2091-pre-' + key): return
    enqueue(f"\n### PRETRIGGER cpu{CPU} {payload}\n", ser=True)
    for c in range(8): dump_irqstack(c)
    dump_vmcheck(); dump_irqinfo()
    for c in range(8): dump_tasks(c)

def do_stall(cpus, key):
    if not try_lock('m2091-stall-' + key): return
    enqueue(f"\n### STALLDUMP cpu{CPU} cpus={sorted(cpus)}\n", ser=True)
    for c in sorted(cpus):
        dump_irqstack(c); dump_tasks(c)
    dump_vmcheck(); dump_irqinfo()

def main():
    pin(); init_tty(); init_hb()
    if CPU == 0:
        for p in glob.glob('/dev/shm/m2091-peer-*'):
            try: os.unlink(p)
            except OSError: pass
    threading.Thread(target=sender, daemon=True).start()
    threading.Thread(target=ser_worker, daemon=True).start()
    threading.Thread(target=peer_worker, daemon=True).start()
    threading.Thread(target=hb_thread, daemon=True).start()
    enqueue(f"\n=== irqwatch2 start cpu={CPU} {time.strftime('%Y-%m-%d %H:%M:%S')} tty={'ok' if tty_fd else 'no'} ===\n")
    kfd = None; collecting = False; stall_cpus = set(); last_hb = 0; last_shb = 0; start = time.monotonic()
    cre = re.compile(r'(?m)^\s*(?:!|>\s*)?(\d+)-[^:]*:')
    while True:
        now = time.monotonic()
        if now - last_hb >= 2:
            last_hb = now
            enqueue(f"HB cpu={CPU} up={read_file('/proc/uptime').strip().split()[0]}\n")
        if now - last_shb >= 5:
            last_shb = now
            serial_hb()
        if kfd is None:
            try: kfd = os.open('/dev/kmsg', os.O_RDONLY | os.O_NONBLOCK)
            except Exception:
                time.sleep(1); continue
        try:
            r, _, _ = select.select([kfd], [], [], 0.1)
            if not r: continue
            data = os.read(kfd, 16384)
        except OSError as e:
            if e.errno in (32, 104):
                try: os.close(kfd)
                except Exception: pass
                kfd = None; continue
            time.sleep(0.05); continue
        if not data:
            time.sleep(0.05); continue
        for raw in data.splitlines():
            line = raw.decode('utf-8', 'replace')
            payload = line.split(';', 1)[1] if ';' in line else line
            low = payload.lower()
            prio = 6
            m = re.match(r'^(\d+),', line)
            if m: prio = int(m.group(1))
            if prio <= 4 or any(k in low for k in KW):
                enqueue(f"KMSG cpu{CPU} {line}\n")
            if ('pretimeout event' in low) or ('watchdog: bug' in low) or ('hard lockup' in low) or ('soft lockup' in low):
                up = int(float(read_file('/proc/uptime').strip().split()[0]) // 5)
                do_pretrigger(payload, str(up))
            if ('detected stalls' in low) or ('info: rcu_' in low and 'stall' in low):
                collecting = True; stall_cpus = set()
            if collecting:
                for mm in cre.finditer(payload):
                    stall_cpus.add(int(mm.group(1)))
                if 'detected by' in low:
                    if stall_cpus:
                        up = int(float(read_file('/proc/uptime').strip().split()[0]) // 5)
                        do_stall(stall_cpus, str(up))
                    collecting = False; stall_cpus = set()
        time.sleep(0.005)

if __name__ == '__main__':
    main()

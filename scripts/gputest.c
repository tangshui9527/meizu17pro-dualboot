/* freestanding aarch64-linux GPU submit smoke test for msm (a650) */
typedef unsigned char u8; typedef unsigned int u32; typedef unsigned long long u64; typedef long long s64; typedef int s32; typedef unsigned long usize;

static long sc(long n, long a0, long a1, long a2, long a3, long a4, long a5) {
    register long x0 __asm__("x0") = a0; register long x1 __asm__("x1") = a1;
    register long x2 __asm__("x2") = a2; register long x3 __asm__("x3") = a3;
    register long x4 __asm__("x4") = a4; register long x5 __asm__("x5") = a5;
    register long x8 __asm__("x8") = n;
    __asm__ volatile("svc #0" : "+r"(x0) : "r"(x1), "r"(x2), "r"(x3), "r"(x4), "r"(x5), "r"(x8) : "memory");
    return x0;
}
static long sys_write(int fd, const void *b, usize n){ return sc(64, fd, (long)b, (long)n, 0,0,0); }
static long sys_openat(int dfd, const char *p, int fl, int mode){ return sc(56, dfd, (long)p, fl, mode, 0,0); }
static long sys_ioctl(int fd, unsigned long req, void *arg){ return sc(29, fd, (long)req, (long)arg, 0,0,0); }
static long sys_close(int fd){ return sc(57, fd,0,0,0,0,0); }
static long sys_mmap(void *addr, usize len, int prot, int flags, int fd, u64 off){ return sc(222, (long)addr, (long)len, prot, flags, fd, (long)off); }
static void sys_exit(int code){ sc(94, code, 0,0,0,0,0); for(;;){} }

void *memset(void *d, int c, usize n){ u8 *p=d; while(n--) *p++=(u8)c; return d; }
void *memcpy(void *d, const void *s, usize n){ u8 *a=d; const u8 *b=s; while(n--) *a++=*b++; return d; }

static void puts_(const char *s){ int n=0; while(s[n]) n++; sys_write(1, s, n); }
static void puthex(u64 v){ char b[19]; b[0]='0'; b[1]='x'; int i; for(i=0;i<16;i++){ int d=(v>>(60-4*i))&0xF; b[2+i]= d<10 ? '0'+d : 'a'+d-10; } b[18]='\n'; sys_write(1, b, 19); }
static void putdec(long v){ char b[24]; int i=23; int neg = v<0; unsigned long u = neg ? -(unsigned long)v : (unsigned long)v; b[i--]='\n'; if(!u){ b[i--]='0'; } while(u){ b[i--]='0'+(u%10); u/=10; } if(neg) b[i--]='-'; sys_write(1, &b[i+1], 23-i); }

#define _IOC_NRBITS 8
#define _IOC_TYPEBITS 8
#define _IOC_SIZEBITS 14
#define _IOC_NRSHIFT 0
#define _IOC_TYPESHIFT (_IOC_NRSHIFT+_IOC_NRBITS)
#define _IOC_SIZESHIFT (_IOC_TYPESHIFT+_IOC_TYPEBITS)
#define _IOC_DIRSHIFT (_IOC_SIZESHIFT+_IOC_SIZEBITS)
#define _IOC_NONE 0U
#define _IOC_WRITE 1U
#define _IOC_READ 2U
#define _IOC(dir,type,nr,size) (((dir) << _IOC_DIRSHIFT) | ((type) << _IOC_TYPESHIFT) | ((nr) << _IOC_NRSHIFT) | ((size) << _IOC_SIZESHIFT))
#define DRM_IOWR(nr,type) _IOC(_IOC_READ|_IOC_WRITE, 'd', nr, sizeof(type))
#define DRM_IOW(nr,type)  _IOC(_IOC_WRITE, 'd', nr, sizeof(type))
#define DRM_COMMAND_BASE 0x40
#define DRM_IOCTL_MSM_GET_PARAM        DRM_IOWR(DRM_COMMAND_BASE + 0x00, struct drm_msm_param)
#define DRM_IOCTL_MSM_GEM_NEW          DRM_IOWR(DRM_COMMAND_BASE + 0x02, struct drm_msm_gem_new)
#define DRM_IOCTL_MSM_GEM_INFO         DRM_IOWR(DRM_COMMAND_BASE + 0x03, struct drm_msm_gem_info)
#define DRM_IOCTL_MSM_GEM_CPU_PREP     DRM_IOW (DRM_COMMAND_BASE + 0x04, struct drm_msm_gem_cpu_prep)
#define DRM_IOCTL_MSM_GEM_CPU_FINI     DRM_IOW (DRM_COMMAND_BASE + 0x05, struct drm_msm_gem_cpu_fini)
#define DRM_IOCTL_MSM_GEM_SUBMIT       DRM_IOWR(DRM_COMMAND_BASE + 0x06, struct drm_msm_gem_submit)
#define DRM_IOCTL_MSM_WAIT_FENCE       DRM_IOW (DRM_COMMAND_BASE + 0x07, struct drm_msm_wait_fence)
#define DRM_IOCTL_MSM_SUBMITQUEUE_NEW    DRM_IOWR(DRM_COMMAND_BASE + 0x0A, struct drm_msm_submitqueue)

struct drm_msm_param { u32 pipe; u32 param; u64 value; u32 len; u32 pad; };
struct drm_msm_gem_new { u64 size; u32 flags; u32 handle; };
struct drm_msm_gem_info { u32 handle; u32 info; u64 value; u32 len; u32 pad; };
struct drm_msm_timespec { s64 tv_sec; s64 tv_nsec; };
struct drm_msm_gem_cpu_prep { u32 handle; u32 op; struct drm_msm_timespec timeout; };
struct drm_msm_gem_cpu_fini { u32 handle; };
struct drm_msm_gem_submit_bo { u32 flags; u32 handle; u64 presumed; };
struct drm_msm_gem_submit_cmd { u32 type; u32 submit_idx; u32 submit_offset; u32 size; u32 pad; u32 nr_relocs; u64 relocs; };
struct drm_msm_gem_submit {
    u32 flags; u32 fence; u32 nr_bos; u32 nr_cmds; u64 bos; u64 cmds;
    s32 fence_fd; u32 queueid; u64 in_syncobjs; u64 out_syncobjs;
    u32 nr_in_syncobjs; u32 nr_out_syncobjs; u32 syncobj_stride; u32 pad;
};
struct drm_msm_submitqueue { u32 flags; u32 prio; u32 id; };
struct drm_msm_wait_fence { u32 fence; u32 flags; struct drm_msm_timespec timeout; u32 queueid; };

static long getparam(int fd, u32 param, u64 *out){
    struct drm_msm_param p; memset(&p, 0, sizeof(p));
    p.pipe = 0x10; p.param = param;
    long r = sys_ioctl(fd, DRM_IOCTL_MSM_GET_PARAM, &p);
    if (out) *out = p.value;
    return r;
}

void _start(void){
    long fd = sys_openat(-100, "/dev/dri/renderD128", 2 /*O_RDWR*/, 0);
    puts_("open fd="); putdec(fd);
    if (fd < 0) sys_exit(1);

    u64 v=0; long r;
    r = getparam(fd, 0x02 /*GMEM_SIZE*/, &v); puts_("GMEM_SIZE r="); putdec(r); puts_("  v="); puthex(v);
    r = getparam(fd, 0x03 /*CHIP_ID*/, &v); puts_("CHIP_ID r="); putdec(r); puts_("  v="); puthex(v);
    r = getparam(fd, 0x09 /*FAULTS*/, &v); puts_("FAULTS_before r="); putdec(r); puts_("  v="); putdec((long)v);
    r = getparam(fd, 0x0a /*SUSPENDS*/, &v); puts_("SUSPENDS_before r="); putdec(r); puts_("  v="); putdec((long)v);

    struct drm_msm_submitqueue q; memset(&q, 0, sizeof(q));
    r = sys_ioctl(fd, DRM_IOCTL_MSM_SUBMITQUEUE_NEW, &q);
    puts_("SUBMITQUEUE_NEW r="); putdec(r); puts_("  id="); putdec(q.id);
    if (r < 0) sys_exit(2);

    struct drm_msm_gem_new gn; memset(&gn, 0, sizeof(gn));
    gn.size = 4096; gn.flags = 0x00020000 /*MSM_BO_WC*/;
    r = sys_ioctl(fd, DRM_IOCTL_MSM_GEM_NEW, &gn);
    puts_("GEM_NEW r="); putdec(r); puts_("  handle="); putdec(gn.handle);
    if (r < 0) sys_exit(3);

    struct drm_msm_gem_info gi; memset(&gi, 0, sizeof(gi));
    gi.handle = gn.handle; gi.info = 0 /*GET_OFFSET*/;
    r = sys_ioctl(fd, DRM_IOCTL_MSM_GEM_INFO, &gi);
    puts_("GEM_INFO offset r="); putdec(r); puts_("  off="); puthex(gi.value);

    long map = sys_mmap(0, 4096, 3 /*RW*/, 1 /*SHARED*/, (int)fd, gi.value);
    puts_("mmap="); puthex((u64)map);
    if (map < 0 && map > -4096) sys_exit(4);

    u32 *p = (u32*)map;
    p[0] = 0x70E50001; /* CP_SET_MARKER cnt=1 */
    p[1] = 0x00000101; /* IFPC disable */
    __asm__ volatile("dsb sy" ::: "memory");

    struct drm_msm_gem_cpu_prep cp; memset(&cp, 0, sizeof(cp));
    cp.handle = gn.handle; cp.op = 2 /*MSM_PREP_WRITE*/;
    r = sys_ioctl(fd, DRM_IOCTL_MSM_GEM_CPU_PREP, &cp);
    puts_("CPU_PREP r="); putdec(r);

    struct drm_msm_gem_submit_bo bo; memset(&bo, 0, sizeof(bo));
    bo.flags = 0x3 /*READ|WRITE*/; bo.handle = gn.handle; bo.presumed = 0;
    struct drm_msm_gem_submit_cmd cmd; memset(&cmd, 0, sizeof(cmd));
    cmd.type = 1 /*BUF*/; cmd.submit_idx = 0; cmd.submit_offset = 0; cmd.size = 8; cmd.nr_relocs = 0;
    struct drm_msm_gem_submit s; memset(&s, 0, sizeof(s));
    s.flags = 0x80000000 /*NO_IMPLICIT*/ | 0x10 /*MSM_PIPE_3D0*/;
    s.nr_bos = 1; s.nr_cmds = 1; s.bos = (u64)&bo; s.cmds = (u64)&cmd; s.queueid = q.id;
    puts_("sizeof submit="); putdec(sizeof(s)); puts_(" bo="); putdec(sizeof(bo)); puts_(" cmd="); putdec(sizeof(cmd));
    r = sys_ioctl(fd, DRM_IOCTL_MSM_GEM_SUBMIT, &s);
    puts_("SUBMIT r="); putdec(r); puts_("  fence="); puthex(s.fence);
    if (r < 0) sys_exit(5);

    struct drm_msm_wait_fence wf; memset(&wf, 0, sizeof(wf));
    wf.fence = s.fence; wf.flags = 0; wf.queueid = q.id;
    { struct { s64 tv_sec; s64 tv_nsec; } ts; sc(113, 1, (long)&ts, 0,0,0,0); /* clock_gettime MONOTONIC */
      wf.timeout.tv_sec = ts.tv_sec + 5; wf.timeout.tv_nsec = ts.tv_nsec; }
    puts_("sizeof wait_fence="); putdec(sizeof(wf));
    r = sys_ioctl(fd, DRM_IOCTL_MSM_WAIT_FENCE, &wf);
    puts_("WAIT_FENCE r="); putdec(r);

    r = getparam(fd, 0x09 /*FAULTS*/, &v); puts_("FAULTS_after r="); putdec(r); puts_("  v="); putdec((long)v);
    r = getparam(fd, 0x0a /*SUSPENDS*/, &v); puts_("SUSPENDS_after r="); putdec(r); puts_("  v="); putdec((long)v);
    puts_("DONE\n");
    sys_exit(0);
}

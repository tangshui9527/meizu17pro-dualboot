// SPDX-License-Identifier: GPL-2.0
#include <linux/module.h>
#include <linux/kernel.h>
#include <linux/proc_fs.h>
#include <linux/fs.h>
#include <linux/sched.h>
#include <linux/sched/task.h>
#include <linux/sched/task_stack.h>
#include <linux/pid.h>
#include <linux/uaccess.h>
#include <linux/slab.h>
#include <linux/vmalloc.h>
#include <linux/kallsyms.h>
#include <linux/string.h>
#include <asm/ptrace.h>
#include <asm/processor.h>
#include <linux/mmzone.h>
#include <linux/seq_file.h>
#include <linux/atomic.h>

#define OUTSZ (64 * 1024)
struct dump_ctx {
	char *buf;
	size_t len;
	loff_t pos;
};

static void appf(struct dump_ctx *c, const char *fmt, ...)
{
	va_list args;
	int n;
	if (c->len >= OUTSZ - 1)
		return;
	va_start(args, fmt);
	n = vsnprintf(c->buf + c->len, OUTSZ - c->len, fmt, args);
	va_end(args);
	if (n > 0) {
		if (c->len + n >= OUTSZ)
			c->len = OUTSZ - 1;
		else
			c->len += n;
	}
}

static void dump_one(struct task_struct *t, int tid, char *snap,
		     unsigned long orig_base, struct dump_ctx *c)
{
	unsigned long end, i;
	char sym[256];
	unsigned long saved_pc = thread_saved_pc(t);

	appf(c, "\n===== STACKDUMP tid=%d pid=%d comm=%s state=%lx cpu=%d on_cpu=%d mm=%d saved_pc=%pS saved_fp=%px =====\n",
	     tid, t->pid, t->comm, READ_ONCE(t->__state), task_cpu(t),
#ifdef CONFIG_SMP
	     t->on_cpu,
#else
	     0,
#endif
	     t->mm ? 1 : 0, (void *)saved_pc, (void *)thread_saved_fp(t));
#ifdef CONFIG_ARM64
	if (t->mm) {
		struct pt_regs *regs = task_pt_regs(t);
		if (regs)
			appf(c, "pt_regs pc=%pS pstate=%llx sp=%llx x8=%llu x0=%llx x1=%llx x2=%llx\n",
			     (void *)regs->pc, regs->pstate, regs->sp,
			     regs->regs[8], regs->regs[0], regs->regs[1], regs->regs[2]);
	}
#endif
	if (saved_pc) {
		sprint_symbol(sym, saved_pc);
		appf(c, "saved_pc_sym %s\n", sym);
	}
	/* snap has the same layout as the original stack, so frame records
	 * contain pointers into orig_base..orig_base+THREAD_SIZE.
	 */
	end = orig_base + THREAD_SIZE;
	for (i = 0; i + 16 <= THREAD_SIZE; i += 8) {
		unsigned long fp, lr;
		memcpy(&fp, snap + i, 8);
		memcpy(&lr, snap + i + 8, 8);
		if (fp >= orig_base && fp < end && fp > orig_base + i &&
		    (fp & 7) == 0 && lr) {
			sprint_symbol(sym, lr);
			if (sym[0] != '0')
				appf(c, "FRAME off=%04lx parent_off=%04lx lr=%016lx %s\n",
				     i, fp - orig_base, lr, sym);
		}
	}
	for (i = 0; i + 8 <= THREAD_SIZE; i += 8) {
		unsigned long val;
		memcpy(&val, snap + i, 8);
		if (!val)
			continue;
		sprint_symbol(sym, val);
		if (sym[0] != '0')
			appf(c, "SYM off=%04lx val=%016lx %s\n", i, val, sym);
	}
}

static int dump_open(struct inode *inode, struct file *file)
{
	struct dump_ctx *c = kzalloc(sizeof(*c), GFP_KERNEL);
	if (!c)
		return -ENOMEM;
	c->buf = vzalloc(OUTSZ);
	if (!c->buf) {
		kfree(c);
		return -ENOMEM;
	}
	file->private_data = c;
	return 0;
}

static int dump_release(struct inode *inode, struct file *file)
{
	struct dump_ctx *c = file->private_data;
	if (c) {
		vfree(c->buf);
		kfree(c);
	}
	return 0;
}

static ssize_t dump_write(struct file *file, const char __user *ubuf, size_t len, loff_t *off)
{
	struct dump_ctx *c = file->private_data;
	char kbuf[32];
	int tid;
	struct task_struct *t;
	char *snap;
	unsigned long orig_base;

	if (len >= sizeof(kbuf))
		return -EINVAL;
	if (copy_from_user(kbuf, ubuf, len))
		return -EFAULT;
	kbuf[len] = 0;
	if (kstrtoint(strstrip(kbuf), 10, &tid) || tid <= 0)
		return -EINVAL;
	t = get_pid_task(find_vpid(tid), PIDTYPE_PID);
	if (!t)
		return -ESRCH;
	snap = vmalloc(THREAD_SIZE);
	if (!snap) {
		put_task_struct(t);
		return -ENOMEM;
	}
	orig_base = (unsigned long)task_stack_page(t);
	memcpy(snap, task_stack_page(t), THREAD_SIZE);
	c->len = 0;
	c->pos = 0;
	c->buf[0] = 0;
	dump_one(t, tid, snap, orig_base, c);
	vfree(snap);
	put_task_struct(t);
	return len;
}

static ssize_t dump_read(struct file *file, char __user *ubuf, size_t len, loff_t *off)
{
	struct dump_ctx *c = file->private_data;
	return simple_read_from_buffer(ubuf, len, &c->pos, c->buf, c->len);
}

static const struct proc_ops dump_pops = {
	.proc_open = dump_open,
	.proc_read = dump_read,
	.proc_write = dump_write,
	.proc_release = dump_release,
};


static unsigned long node_data_addr;
module_param(node_data_addr, ulong, 0644);
MODULE_PARM_DESC(node_data_addr, "runtime address of node_data array (from /proc/kallsyms)");

static bool kptr_ok(unsigned long p)
{
	return p >= 0xffff000000000000UL && (p & 7) == 0;
}

static int vmcheck_show(struct seq_file *m, void *v)
{
	struct pglist_data **nd;
	struct pglist_data *pgdat;
	int i, o, mt, bad;
	unsigned long total;
	u32 raw;

	if (!kptr_ok(node_data_addr)) {
		seq_printf(m, "node_data_addr invalid: %px\n", (void *)node_data_addr);
		return 0;
	}
	nd = (struct pglist_data **)node_data_addr;
	pgdat = READ_ONCE(nd[0]);
	seq_printf(m, "node_data=%px pgdat=%px\n", nd, pgdat);
	if (!kptr_ok((unsigned long)pgdat))
		return 0;
	seq_printf(m, "pgdat nr_zones=%d node_start_pfn=%lx node_present=%lx node_spanned=%lx\n",
		   pgdat->nr_zones, pgdat->node_start_pfn,
		   pgdat->node_present_pages, pgdat->node_spanned_pages);
	for (i = 0; i < MAX_NR_ZONES; i++) {
		struct zone *z = &pgdat->node_zones[i];
		unsigned long managed = atomic_long_read(&z->managed_pages);
		if (!managed && !z->spanned_pages)
			continue;
		memcpy(&raw, &z->lock, sizeof(raw));
		total = 0; bad = 0;
		for (o = 0; o < NR_PAGE_ORDERS; o++) {
			total += z->free_area[o].nr_free;
			for (mt = 0; mt < MIGRATE_TYPES; mt++) {
				struct list_head *h = &z->free_area[o].free_list[mt];
				if (!kptr_ok((unsigned long)h->next) ||
				    !kptr_ok((unsigned long)h->prev))
					bad++;
			}
		}
		seq_printf(m, "zone[%d] name=%s init=%d start_pfn=%lx spanned=%lx present=%lx managed=%lu flags=%lx\n",
			   i, kptr_ok((unsigned long)z->name) ? z->name : "?",
			   z->initialized, z->zone_start_pfn, z->spanned_pages,
			   z->present_pages, managed, z->flags);
		seq_printf(m, "  lock_raw=0x%08x locked=%u pending=%u tail=0x%x trylock_free=%px\n",
			   raw, raw & 0xff, (raw >> 8) & 0xff, raw >> 16,
			   (void *)READ_ONCE(z->trylock_free_pages.first));
		seq_printf(m, "  free_area_total=%lu vm_free_pages=%ld bad_list_heads=%d\n",
			   total, atomic_long_read(&z->vm_stat[NR_FREE_PAGES]), bad);
		for (o = 0; o < NR_PAGE_ORDERS; o++) {
			if (!z->free_area[o].nr_free)
				continue;
			seq_printf(m, "  order[%d] nr_free=%lu",
				   o, z->free_area[o].nr_free);
			for (mt = 0; mt < MIGRATE_TYPES; mt++) {
				struct list_head *h = &z->free_area[o].free_list[mt];
				if (!list_empty(h))
					seq_printf(m, " mt%d=%px/%px", mt,
						   (void *)h->next, (void *)h->prev);
			}
			seq_putc(m, '\n');
		}
	}
	return 0;
}



static unsigned long irq_stack_ptr_off;
module_param(irq_stack_ptr_off, ulong, 0644);
MODULE_PARM_DESC(irq_stack_ptr_off, "kallsyms value of __percpu irq_stack_ptr");

static unsigned long percpu_offset_addr;
module_param(percpu_offset_addr, ulong, 0644);
MODULE_PARM_DESC(percpu_offset_addr, "runtime address of __per_cpu_offset array");

struct irqdump_ctx { char *buf; size_t len; loff_t pos; };

static void iappf(struct irqdump_ctx *c, const char *fmt, ...)
{
	va_list args; int n;
	if (c->len >= OUTSZ - 1) return;
	va_start(args, fmt);
	n = vsnprintf(c->buf + c->len, OUTSZ - c->len, fmt, args);
	va_end(args);
	if (n > 0) {
		if (c->len + n >= OUTSZ) c->len = OUTSZ - 1;
		else c->len += n;
	}
}

static int irqdump_open(struct inode *inode, struct file *file)
{
	struct irqdump_ctx *c = kzalloc(sizeof(*c), GFP_KERNEL);
	if (!c) return -ENOMEM;
	c->buf = vzalloc(OUTSZ);
	if (!c->buf) { kfree(c); return -ENOMEM; }
	file->private_data = c;
	return 0;
}

static int irqdump_release(struct inode *inode, struct file *file)
{
	struct irqdump_ctx *c = file->private_data;
	if (c) { vfree(c->buf); kfree(c); }
	return 0;
}

static ssize_t irqdump_write(struct file *file, const char __user *ubuf, size_t len, loff_t *off)
{
	struct irqdump_ctx *c = file->private_data;
	char kbuf[32];
	int cpu;
	unsigned long *offs, slot, base, end, i;
	char sym[256];
	char *snap;

	if (len >= sizeof(kbuf)) return -EINVAL;
	if (copy_from_user(kbuf, ubuf, len)) return -EFAULT;
	kbuf[len] = 0;
	if (kstrtoint(strstrip(kbuf), 10, &cpu) || cpu < 0 || cpu >= NR_CPUS)
		return -EINVAL;
	c->len = 0; c->pos = 0; c->buf[0] = 0;
	if (!kptr_ok(percpu_offset_addr) || !irq_stack_ptr_off) {
		iappf(c, "BADPARAM percpu_offset_addr=%px irq_stack_ptr_off=%lx\n",
		      (void *)percpu_offset_addr, irq_stack_ptr_off);
		return len;
	}
	offs = (unsigned long *)percpu_offset_addr;
	slot = irq_stack_ptr_off + READ_ONCE(offs[cpu]);
	base = READ_ONCE(*(unsigned long *)slot);
	iappf(c, "\n===== IRQSTACK cpu=%d slot=%px base=%px size=%d =====\n",
	      cpu, (void *)slot, (void *)base, THREAD_SIZE);
	if (!base || (base & 7) || base < 0xffff000000000000UL) {
		iappf(c, "BADBASE\n");
		return len;
	}
	end = base + THREAD_SIZE;
	snap = vmalloc(THREAD_SIZE);
	if (!snap) { iappf(c, "NOMEM\n"); return len; }
	memcpy(snap, (void *)base, THREAD_SIZE);
	/* frame records */
	for (i = 0; i + 16 <= THREAD_SIZE; i += 8) {
		unsigned long fp, lr;
		memcpy(&fp, snap + i, 8);
		memcpy(&lr, snap + i + 8, 8);
		if (fp >= base && fp < end && (fp & 7) == 0 && lr) {
			sprint_symbol(sym, lr);
			if (sym[0] != '0')
				iappf(c, "IFRAME off=%04lx parent_off=%04lx lr=%016lx %s\n",
				      i, fp - base, lr, sym);
		}
	}
	/* every kernel text pointer on the IRQ stack */
	for (i = 0; i + 8 <= THREAD_SIZE; i += 8) {
		unsigned long val;
		memcpy(&val, snap + i, 8);
		if (!val || val < 0xffff000000000000UL) continue;
		sprint_symbol(sym, val);
		if (sym[0] != '0')
			iappf(c, "ISYM off=%04lx val=%016lx %s\n", i, val, sym);
	}
	/* raw first 0x100 bytes from top */
	iappf(c, "-- top raw --\n");
	for (i = THREAD_SIZE - 0x100; i < THREAD_SIZE; i += 8) {
		unsigned long val = 0;
		memcpy(&val, snap + i, 8);
		if (val) iappf(c, "IRAW off=%04lx val=%016lx\n", i, val);
	}
	vfree(snap);
	return len;
}

static ssize_t irqdump_read(struct file *file, char __user *ubuf, size_t len, loff_t *off)
{
	struct irqdump_ctx *c = file->private_data;
	return simple_read_from_buffer(ubuf, len, &c->pos, c->buf, c->len);
}

static const struct proc_ops irqdump_pops = {
	.proc_open = irqdump_open,
	.proc_read = irqdump_read,
	.proc_write = irqdump_write,
	.proc_release = irqdump_release,
};

static int __init stackdump_init(void)
{
	if (!proc_create("m2091_stackdump", 0666, NULL, &dump_pops))
		return -ENOMEM;
	if (!proc_create("m2091_irqstack", 0666, NULL, &irqdump_pops))
		pr_warn("m2091_irqstack create failed\n");
	if (!proc_create_single("m2091_vmcheck", 0444, NULL, vmcheck_show))
		pr_warn("m2091_vmcheck create failed\n");
	pr_info("m2091_stackdump loaded\n");
	return 0;
}

static void __exit stackdump_exit(void)
{
	remove_proc_entry("m2091_vmcheck", NULL);
	remove_proc_entry("m2091_irqstack", NULL);
	remove_proc_entry("m2091_stackdump", NULL);
}

module_init(stackdump_init);
module_exit(stackdump_exit);
MODULE_LICENSE("GPL");
MODULE_DESCRIPTION("m2091 raw task stack dumper");

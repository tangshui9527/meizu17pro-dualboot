#!/bin/sh
if [ -e /proc/m2091_irqstack ]; then exit 0; fi
N=$(grep ' node_data$' /proc/kallsyms | awk '{print $1}')
I=$(grep ' irq_stack_ptr$' /proc/kallsyms | awk '{print $1}')
P=$(grep ' __per_cpu_offset$' /proc/kallsyms | awk '{print $1}')
rmmod m2091_stackdump 2>/dev/null || true
insmod /usr/local/lib/m2091_stackdump.ko node_data_addr=0x$N irq_stack_ptr_off=0x$I percpu_offset_addr=0x$P

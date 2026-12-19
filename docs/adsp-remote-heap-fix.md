# SM8250 ADSP RPC remote heap must be `no-map`

## Root cause

`arch/arm64/boot/dts/qcom/sm8250.dtsi` declared `adsp-rpc-remote-heap` as a
`reusable` `shared-dma-pool` (8 MiB, dynamically allocated below 2 GiB):

```
adsp_rpc_remote_heap_mem: adsp-rpc-remote-heap {
	compatible = "shared-dma-pool";
	alloc-ranges = <0x0 0x80000000 0x0 0x80000000>;
	reusable;
	alignment = <0x0 0x400000>;
	size = <0x0 0x800000>;
};
```

At boot fastrpc calls `qcom_scm_assign_mem()` to hand the whole region to
LPASS and `ADSP_HEAP` without retaining HLOS access.  Because the node was
marked `reusable`, Linux still registered it as an 8 MiB reusable CMA pool and
could hand those pages to anonymous memory / THP under memory pressure.  The
first CPU touch of a page that TrustZone/XPU no longer maps for HLOS kills
that CPU silently (no NMI response); other CPUs then wait on IPIs / TLB
shootdowns until the watchdog fires.

This matches the upstream fix posted to LKML:
<https://lkml.indiana.edu/hypermail/linux/kernel/2611.3/08757.html>

## Fix

Mark the reserved memory `no-map`:

```diff
-			reusable;
+			no-map;
```

With this change `CmaTotal` drops from 40960 kB to 32768 kB, while
`/dev/fastrpc-adsp` and the fastrpc ADC assignment keep working.

## Verified on Meizu 17 Pro (m2091)

Boot log with the fixed DTB:

```
OF: reserved mem: initialized node adsp-rpc-remote-heap, compatible id shared-dma-pool
OF: reserved mem: 0x00000000ff800000..0x00000000ffffffff (8192 KiB) nomap non-reusable adsp-rpc-remote-heap
CmaTotal:          32768 kB
CmaFree:           30708 kB
/dev/fastrpc-adsp
```

The tested boot image is `out/debian-recovery-adsp-nomap-avb.img` (sha256
`4dad3b88a120021b2d89a3109547234af44d59b164d214b0ed2dff33273c9964`), flashed
to the `recovery` partition.

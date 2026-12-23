// SPDX-License-Identifier: GPL-2.0
#include <linux/module.h>
#include <linux/kernel.h>
#include <linux/mm.h>
#include <linux/gfp.h>
#include <linux/io.h>
#include <linux/firmware/qcom/qcom_scm.h>

static const char *vmid_name(int v)
{
	switch (v) {
	case QCOM_SCM_VMID_HLOS: return "HLOS(3)";
	case QCOM_SCM_VMID_SSC_Q6: return "SSC(5)";
	case QCOM_SCM_VMID_ADSP_Q6: return "ADSP(6)";
	case QCOM_SCM_VMID_MSS_MSA: return "MSS(15)";
	case QCOM_SCM_VMID_LPASS: return "LPASS(22)";
	case QCOM_SCM_VMID_ADSP_HEAP: return "ADSP_HEAP(37)";
	case QCOM_SCM_VMID_CDSP: return "CDSP(30)";
	default: return "?";
	}
}

static int try_combo(int idx, const int *vmids, int n, int perm)
{
	struct page *page;
	phys_addr_t pa;
	u64 src = BIT(QCOM_SCM_VMID_HLOS);
	struct qcom_scm_vmperm dst[6];
	int i, ret;

	if (n > 6)
		return -E2BIG;
	page = alloc_page(GFP_KERNEL | __GFP_ZERO);
	if (!page)
		return -ENOMEM;
	pa = page_to_phys(page);
	for (i = 0; i < n; i++) {
		dst[i].vmid = vmids[i];
		dst[i].perm = (vmids[i] == QCOM_SCM_VMID_HLOS) ? QCOM_SCM_PERM_RW : perm;
	}
	ret = qcom_scm_assign_mem(pa, PAGE_SIZE, &src, dst, n);
	pr_info("VMIDTEST %d pa=%#llx n=%d ret=%d :", idx, (u64)pa, n, ret);
	for (i = 0; i < n; i++)
		pr_cont(" %s", vmid_name(vmids[i]));
	pr_cont("\n");
	__free_page(page);
	return ret;
}

static int __init vmid_diag_init(void)
{
	static const int c1[] = { QCOM_SCM_VMID_HLOS, QCOM_SCM_VMID_SSC_Q6 };
	static const int c2[] = { QCOM_SCM_VMID_HLOS, QCOM_SCM_VMID_SSC_Q6, QCOM_SCM_VMID_ADSP_Q6 };
	static const int c3[] = { QCOM_SCM_VMID_HLOS, QCOM_SCM_VMID_MSS_MSA, QCOM_SCM_VMID_SSC_Q6 };
	static const int c4[] = { QCOM_SCM_VMID_HLOS, QCOM_SCM_VMID_MSS_MSA,
				  QCOM_SCM_VMID_SSC_Q6, QCOM_SCM_VMID_ADSP_Q6 };
	static const int c5[] = { QCOM_SCM_VMID_HLOS, QCOM_SCM_VMID_SSC_Q6,
				  QCOM_SCM_VMID_ADSP_Q6, QCOM_SCM_VMID_MSS_MSA };
	static const int c6[] = { QCOM_SCM_VMID_HLOS, QCOM_SCM_VMID_LPASS, QCOM_SCM_VMID_ADSP_HEAP };
	static const int c7[] = { QCOM_SCM_VMID_HLOS, QCOM_SCM_VMID_SSC_Q6, QCOM_SCM_VMID_LPASS };
	static const int c8[] = { QCOM_SCM_VMID_HLOS, QCOM_SCM_VMID_SSC_Q6,
				  QCOM_SCM_VMID_ADSP_Q6, QCOM_SCM_VMID_LPASS };
	static const int c9[] = { QCOM_SCM_VMID_HLOS, QCOM_SCM_VMID_SSC_Q6, QCOM_SCM_VMID_ADSP_HEAP };
	static const int c10[] = { QCOM_SCM_VMID_SSC_Q6 };

	if (!qcom_scm_is_available()) {
		pr_err("VMIDTEST: scm not available\n");
		return 0;
	}
	pr_info("VMIDTEST: start\n");
	try_combo(1, c1, ARRAY_SIZE(c1), QCOM_SCM_PERM_RWX);
	try_combo(2, c2, ARRAY_SIZE(c2), QCOM_SCM_PERM_RWX);
	try_combo(3, c3, ARRAY_SIZE(c3), QCOM_SCM_PERM_RWX);
	try_combo(4, c4, ARRAY_SIZE(c4), QCOM_SCM_PERM_RWX);
	try_combo(5, c5, ARRAY_SIZE(c5), QCOM_SCM_PERM_RWX);
	try_combo(6, c6, ARRAY_SIZE(c6), QCOM_SCM_PERM_RWX);
	try_combo(7, c7, ARRAY_SIZE(c7), QCOM_SCM_PERM_RWX);
	try_combo(8, c8, ARRAY_SIZE(c8), QCOM_SCM_PERM_RWX);
	try_combo(9, c9, ARRAY_SIZE(c9), QCOM_SCM_PERM_RWX);
	try_combo(10, c10, ARRAY_SIZE(c10), QCOM_SCM_PERM_RWX);
	try_combo(11, c1, ARRAY_SIZE(c1), QCOM_SCM_PERM_RW);
	pr_info("VMIDTEST: done\n");
	return 0;
}

static void __exit vmid_diag_exit(void) {}

module_init(vmid_diag_init);
module_exit(vmid_diag_exit);
MODULE_LICENSE("GPL");
MODULE_DESCRIPTION("Probe Meizu TZ qcom_scm_assign_mem VMID combinations");
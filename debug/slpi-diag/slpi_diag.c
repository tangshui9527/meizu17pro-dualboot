// SPDX-License-Identifier: GPL-2.0
#include <linux/module.h>
#include <linux/kernel.h>
#include <linux/device.h>
#include <linux/fs.h>
#include <linux/kernel_read_file.h>
#include <linux/slab.h>
#include <linux/vmalloc.h>
#include <linux/elf.h>
#include <linux/arm-smccc.h>
#include <linux/firmware/qcom/qcom_pas.h>
#include <linux/firmware/qcom/qcom_scm.h>

#define FNID(s, c) ((((s) & 0xff) << 8) | ((c) & 0xff))

static unsigned long long addr = 0x89200000;
static unsigned long long size = 0x1500000;
module_param(addr, ullong, 0444);
module_param(size, ullong, 0444);

static int __init slpi_diag_init(void)
{
	struct device *dev;
	const u8 *raw;
	size_t raw_size = 0, ehdr_size, hash_size, mlen;
	const Elf32_Ehdr *ehdr;
	const Elf32_Phdr *phdrs;
	u8 *meta;
	unsigned int i, hash_seg = 0;
	ssize_t ret;

	dev = root_device_register("slpi-diag");
	if (IS_ERR(dev))
		return PTR_ERR(dev);

	ret = kernel_read_file_from_path("/lib/firmware/qcom/sm8250/slpi.mbn", 0,
					 (void **)&raw, INT_MAX, &raw_size, READING_FIRMWARE);
	if (ret < 0) {
		pr_err("slpi_diag: read fw failed %zd\n", ret);
		goto out_unreg;
	}
	pr_info("slpi_diag: fw size %zu\n", raw_size);
	ehdr = (const Elf32_Ehdr *)raw;
	phdrs = (const Elf32_Phdr *)(raw + ehdr->e_phoff);
	for (i = 1; i < ehdr->e_phnum; i++) {
		if ((phdrs[i].p_flags & (7u << 24)) == (2u << 24)) {
			hash_seg = i;
			break;
		}
	}
	if (!hash_seg) {
		pr_err("slpi_diag: no hash segment\n");
		goto out_free_raw;
	}
	ehdr_size = phdrs[0].p_filesz;
	hash_size = phdrs[hash_seg].p_filesz;
	mlen = ehdr_size + hash_size;
	pr_info("slpi_diag: ehdr_size %#zx hash_seg %u hash_size %#zx\n",
		ehdr_size, hash_seg, hash_size);
	if (ehdr_size + hash_size > raw_size ||
	    phdrs[hash_seg].p_offset + hash_size > raw_size) {
		pr_err("slpi_diag: bad meta bounds\n");
		goto out_free_raw;
	}
	meta = kmalloc(mlen, GFP_KERNEL);
	if (!meta)
		goto out_free_raw;
	memcpy(meta, raw, ehdr_size);
	memcpy(meta + ehdr_size, raw + phdrs[hash_seg].p_offset, hash_size);

	{
		struct qcom_pas_context *ctx;
		struct arm_smccc_res res;
		phys_addr_t pa = addr, sz = size;
		unsigned long fn;
		int ret;

		qcom_pas_shutdown(12);
		ctx = devm_qcom_pas_context_alloc(dev, 12, pa, sz);
		if (IS_ERR(ctx)) {
			pr_err("slpi_diag: ctx alloc failed\n");
			goto out_free_raw;
		}
		ret = qcom_pas_init_image(12, meta, mlen, ctx);
		pr_info("slpi_diag: init_image -> %d\n", ret);
		if (!ret) {
			fn = ARM_SMCCC_CALL_VAL(ARM_SMCCC_STD_CALL, ARM_SMCCC_SMC_64,
						ARM_SMCCC_OWNER_SIP, FNID(2, 2));
			arm_smccc_smc(fn, 3, 12, pa, sz, 0, 0, 0, &res);
			pr_info("slpi_diag: TEST addr=%#llx size=%#llx a0=%#lx a1=%#lx\n",
				addr, size, res.a0, res.a1);
			if (res.a0 == 0)
				return -EAGAIN; /* keep state, don't shutdown */
		}
		qcom_pas_metadata_release(ctx);
		qcom_pas_shutdown(12);
	}
	kfree(meta);
out_free_raw:
	vfree(raw);
out_unreg:
	root_device_unregister(dev);
	return 0;
}

static void __exit slpi_diag_exit(void)
{
	pr_info("slpi_diag: exit\n");
}

module_init(slpi_diag_init);
module_exit(slpi_diag_exit);
MODULE_LICENSE("GPL");
MODULE_DESCRIPTION("SLPI PAS mem_setup diagnostic");

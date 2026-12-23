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

static int __init slpi_diag_init(void)
{
	struct device *dev;
	const u8 *raw;
	size_t raw_size = 0, ehdr_size, hash_size, mlen;
	const Elf32_Ehdr *ehdr;
	const Elf32_Phdr *phdrs;
	u8 *meta;
	unsigned int i, hash_seg = 0;
	struct qcom_pas_context *ctx;
	struct arm_smccc_res res;
	unsigned long fn;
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
	pr_info("slpi_diag: ehdr_size %#zx hash_seg %u hash_size %#zx hash_off %#x\n",
		ehdr_size, hash_seg, hash_size, phdrs[hash_seg].p_offset);
	if (ehdr_size + hash_size > raw_size ||
	    phdrs[hash_seg].p_offset + hash_size > raw_size) {
		pr_err("slpi_diag: bad meta bounds\n");
		goto out_free_raw;
	}
	mlen = ehdr_size + hash_size;
	meta = kmalloc(mlen, GFP_KERNEL);
	if (!meta)
		goto out_free_raw;
	memcpy(meta, raw, ehdr_size);
	memcpy(meta + ehdr_size, raw + phdrs[hash_seg].p_offset, hash_size);

	ctx = devm_qcom_pas_context_alloc(dev, 12, 0x89200000, 0x1500000);
	if (IS_ERR(ctx)) {
		pr_err("slpi_diag: alloc ctx failed\n");
		kfree(meta);
		goto out_free_raw;
	}
	ret = qcom_pas_init_image(12, meta, mlen, ctx);
	pr_info("slpi_diag: qcom_pas_init_image -> %zd\n", ret);
	if (!ret) {
		ret = qcom_scm_pas_mem_setup(12, 0x89200000, 0x1500000);
		pr_info("slpi_diag: qcom_scm_pas_mem_setup(0x89200000,0x1500000) -> %zd\n", ret);
	}
	qcom_pas_metadata_release(ctx);

	/* fresh init_image, then call the PIL MEM_SETUP SMC directly */
	ret = qcom_pas_init_image(12, meta, mlen, ctx);
	pr_info("slpi_diag: re-init -> %zd\n", ret);
	if (!ret) {
		fn = ARM_SMCCC_CALL_VAL(ARM_SMCCC_STD_CALL, ARM_SMCCC_SMC_64,
					ARM_SMCCC_OWNER_SIP, FNID(2, 2));
		arm_smccc_smc(fn, 3, 12, 0x89200000, 0x1500000, 0, 0, 0, &res);
		pr_info("slpi_diag: RAW SMC fn=%#lx a0=%#lx a1=%#lx a2=%#lx a3=%#lx\n",
			fn, res.a0, res.a1, res.a2, res.a3);
	}
	qcom_pas_metadata_release(ctx);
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

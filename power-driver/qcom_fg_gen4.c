// SPDX-License-Identifier: GPL-2.0-only
/*
 * Minimal Qualcomm FG gen4 (PM8150B) fuel gauge driver for Meizu 17 Pro.
 *
 * The mainline kernel has no qpnp-fg-gen4 driver.  This driver only reads the
 * live hardware registers (monotonic SOC, battery voltage/current, battery
 * temperature) without touching the SRAM battery profile.  The battery
 * profile loaded by the bootloader / previous OS is used as-is; accuracy in
 * the low-SOC region may be slightly off, but it is enough for a usable
 * capacity / voltage / current readout.
 */

#include <linux/delay.h>
#include <linux/mutex.h>
#include <linux/module.h>
#include <linux/of.h>
#include <linux/platform_device.h>
#include <linux/power_supply.h>
#include <linux/regmap.h>
#include <linux/workqueue.h>

#define FG_ALG_STS		0x4006
#define FG_MONOTONIC_SOC	0x4009
#define FG_MONOTONIC_SOC_CP	0x400A
#define FG_INT_RT_STS		0x4010
#define FG_SOC_READY_BIT	BIT(1)
#define FG_MSOC_EMPTY_BIT	BIT(5)
#define FG_EN_CTL		0x4046
#define FG_ALGORITHM_EN_BIT	BIT(7)
#define FG_RESTART		0x4048
#define FG_RESTART_GO_BIT	BIT(0)

/* Design values; matches the Meizu 17 Pro 4500 mAh / 17.4 Wh battery. */
#define FG_DESIGN_CAPACITY_UAH	4500000
#define FG_DESIGN_ENERGY_UWH	17400000
#define FG_VOLTAGE_MAX_DESIGN_UV	4450000
#define FG_VOLTAGE_MIN_DESIGN_UV	3400000

#define FG_BATT_TEMP_LSB	0x4150
#define FG_BATT_TEMP_MSB	0x4151
#define FG_VBATT_LSB		0x41A0
#define FG_VBATT_MSB		0x41A1
#define FG_IBATT_LSB		0x41A2
#define FG_IBATT_MSB		0x41A3
#define FG_VBATT_LSB_CP		0x41A6
#define FG_VBATT_MSB_CP		0x41A7
#define FG_IBATT_LSB_CP		0x41A8
#define FG_IBATT_MSB_CP		0x41A9
/* PM8150B FG MEM_IF (base 0x4300) direct SRAM access. */
#define FG_MEM_IF_BASE			0x4300
#define FG_MEM_IF_INT_RT_STS		0x4310
#define FG_MEM_IF_MEM_ARB_CFG		0x4340
#define FG_MEM_IF_MEM_INTF_CFG		0x4350
#define FG_MEM_ARB_REQ_BIT		BIT(0)
#define FG_MEM_ACCESS_REQ_BIT		BIT(7)
#define FG_IACS_SLCT_BIT		BIT(5)
#define FG_GEN4_MEM_GNT_BIT		BIT(3)
#define FG_GEN4_DMA_XCP_BIT		BIT(2)
#define FG_MEM_IF_DMA_STS		0x4370
#define FG_MEM_IF_DMA_CTL		0x4371
#define FG_DMA_WRITE_ERR_BIT		BIT(1)
#define FG_DMA_READ_ERR_BIT		BIT(2)
#define FG_DMA_CLEAR_LOG_BIT		BIT(0)
#define FG_DMA_ADDR_KIND_BIT		BIT(1)
#define FG_MEM_ARB_LO_LATENCY_BIT	BIT(1)
#define FG_MEM_CLR_LOG_BIT		BIT(2)
#define FG_BATT_INFO_PEEK_MUX4		0x41EE
#define FG_ALG_ACTIVE_PEEK_CFG		0xac
/* Word 328 (BATT_TEMP_WORD) lives in GEN4 DMA4 partition. */
#define FG_SRAM_BATT_TEMP_ADDR		0x4858

#define FG_VOLT_NUMR		122070
#define FG_VOLT_DENR		1000
#define FG_CURR_NUMR		488281
#define FG_CURR_DENR		1000
#define FG_SOC_READY_TIMEOUT_MS	1000

struct fg_chip {
	struct device *dev;
	struct regmap *regmap;
	u32 base;
	struct power_supply *psy;
	struct delayed_work update_work;
	struct mutex sram_lock;
};

static int fg_read_byte(struct fg_chip *fg, u32 off, u8 *val)
{
	unsigned int v;
	int rc;

	rc = regmap_read(fg->regmap, off, &v);
	if (rc)
		return rc;
	*val = v & 0xff;
	return 0;
}

static int fg_write_bits(struct fg_chip *fg, u32 off, u8 mask, u8 val)
{
	return regmap_update_bits(fg->regmap, off, mask, val);
}

/* Read a 16-bit little-endian value, retrying until the _CP shadow matches. */
static int fg_read_checked(struct fg_chip *fg, u32 off, u32 off_cp, u16 *val)
{
	int i, rc;
	u8 lo, hi, clo, chi;

	for (i = 0; i < 5; i++) {
		rc = fg_read_byte(fg, off, &lo);
		if (rc)
			return rc;
		rc = fg_read_byte(fg, off + 1, &hi);
		if (rc)
			return rc;
		rc = fg_read_byte(fg, off_cp, &clo);
		if (rc)
			return rc;
		rc = fg_read_byte(fg, off_cp + 1, &chi);
		if (rc)
			return rc;
		if (lo == clo && hi == chi) {
			*val = lo | (hi << 8);
			return 0;
		}
	}
	return -EAGAIN;
}

static int fg_read_soc_raw(struct fg_chip *fg, u8 *raw)
{
	int i, rc;
	u8 a, b;

	for (i = 0; i < 5; i++) {
		rc = fg_read_byte(fg, FG_MONOTONIC_SOC, &a);
		if (rc)
			return rc;
		rc = fg_read_byte(fg, FG_MONOTONIC_SOC_CP, &b);
		if (rc)
			return rc;
		if (a == b) {
			*raw = a;
			return 0;
		}
	}
	return -EAGAIN;
}

static int fg_get_capacity(struct fg_chip *fg, int *val)
{
	u8 raw;
	int rc;

	rc = fg_read_soc_raw(fg, &raw);
	if (rc)
		return rc;
	*val = DIV_ROUND_CLOSEST(raw * 100, 255);
	*val = clamp(*val, 0, 100);
	return 0;
}

static int fg_get_voltage(struct fg_chip *fg, int *val)
{
	u16 raw;
	int rc;

	rc = fg_read_checked(fg, FG_VBATT_LSB, FG_VBATT_LSB_CP, &raw);
	if (rc)
		return rc;
	*val = div_u64((u64)raw * FG_VOLT_NUMR, FG_VOLT_DENR);
	return 0;
}

static int fg_get_current(struct fg_chip *fg, int *val)
{
	u16 raw;
	int rc, s;

	rc = fg_read_checked(fg, FG_IBATT_LSB, FG_IBATT_LSB_CP, &raw);
	if (rc)
		return rc;
	s = sign_extend32(raw, 15);
	/*
	 * The FG IBATT register is negative while charging on this device.
	 * Report the standard power_supply convention: positive = charging,
	 * negative = discharging (upower and the status fallback rely on it).
	 */
	*val = -div_s64((s64)s * FG_CURR_NUMR, FG_CURR_DENR);
	return 0;
}

static int fg_dma_init(struct fg_chip *fg)
{
	unsigned int sts;
	int rc;

	rc = regmap_read(fg->regmap, FG_MEM_IF_DMA_STS, &sts);
	if (rc)
		return rc;

	if (sts & (FG_DMA_WRITE_ERR_BIT | FG_DMA_READ_ERR_BIT)) {
		rc = fg_write_bits(fg, FG_MEM_IF_DMA_CTL,
				   FG_DMA_CLEAR_LOG_BIT, FG_DMA_CLEAR_LOG_BIT);
		if (rc)
			return rc;
		rc = fg_write_bits(fg, FG_MEM_IF_DMA_CTL,
				   FG_DMA_CLEAR_LOG_BIT, 0);
		if (rc)
			return rc;
	}

	rc = fg_write_bits(fg, FG_MEM_IF_DMA_CTL, FG_DMA_ADDR_KIND_BIT,
			   FG_DMA_ADDR_KIND_BIT);
	if (rc)
		return rc;

	/* Release any stale DMA request first. */
	rc = fg_write_bits(fg, FG_MEM_IF_MEM_INTF_CFG,
			   FG_MEM_ACCESS_REQ_BIT | FG_IACS_SLCT_BIT, 0);
	if (rc)
		return rc;
	rc = fg_write_bits(fg, FG_MEM_IF_MEM_ARB_CFG, FG_MEM_ARB_REQ_BIT, 0);
	if (rc)
		return rc;

	/* Always use low-latency mode and clear the arbitration log bit. */
	rc = fg_write_bits(fg, FG_MEM_IF_MEM_ARB_CFG,
			   FG_MEM_ARB_LO_LATENCY_BIT | FG_MEM_CLR_LOG_BIT,
			   FG_MEM_ARB_LO_LATENCY_BIT);
	if (rc)
		return rc;

	rc = regmap_write(fg->regmap, FG_BATT_INFO_PEEK_MUX4,
			  FG_ALG_ACTIVE_PEEK_CFG);
	return rc;
}

static int fg_get_sram_temp(struct fg_chip *fg, int *val)
{
	unsigned int sts;
	u8 buf[2];
	int i, rc;

	mutex_lock(&fg->sram_lock);

	rc = fg_write_bits(fg, FG_MEM_IF_MEM_ARB_CFG, FG_MEM_ARB_REQ_BIT,
			   FG_MEM_ARB_REQ_BIT);
	if (rc)
		goto out_unlock;

	rc = fg_write_bits(fg, FG_MEM_IF_MEM_INTF_CFG,
			   FG_MEM_ACCESS_REQ_BIT | FG_IACS_SLCT_BIT,
			   FG_MEM_ACCESS_REQ_BIT);
	if (rc)
		goto out_release_arb;

	usleep_range(40, 50);
	for (i = 0; i < 20; i++) {
		rc = regmap_read(fg->regmap, FG_MEM_IF_INT_RT_STS, &sts);
		if (rc)
			goto out_release_all;
		if (sts & FG_GEN4_MEM_GNT_BIT)
			break;
		usleep_range(5000, 6000);
	}
	if (!(sts & FG_GEN4_MEM_GNT_BIT)) {
		rc = -ETIMEDOUT;
		goto out_release_all;
	}

	rc = regmap_bulk_read(fg->regmap, FG_SRAM_BATT_TEMP_ADDR, buf, 2);
	if (rc)
		goto out_release_all;

	/* 10-bit signed, 0.25 degC/LSB; report deci-degC. */
	*val = sign_extend32(buf[0] | (buf[1] << 8), 9) * 100 / 40;

out_release_all:
	fg_write_bits(fg, FG_MEM_IF_MEM_INTF_CFG,
		      FG_MEM_ACCESS_REQ_BIT | FG_IACS_SLCT_BIT, 0);
out_release_arb:
	fg_write_bits(fg, FG_MEM_IF_MEM_ARB_CFG, FG_MEM_ARB_REQ_BIT, 0);
out_unlock:
	mutex_unlock(&fg->sram_lock);
	return rc;
}

static int fg_get_temp(struct fg_chip *fg, int *val)
{
	u8 lo, hi;
	int rc;
	u16 raw;

	rc = fg_get_sram_temp(fg, val);
	if (!rc)
		return 0;

	rc = fg_read_byte(fg, FG_BATT_TEMP_LSB, &lo);
	if (rc)
		return rc;
	rc = fg_read_byte(fg, FG_BATT_TEMP_MSB, &hi);
	if (rc)
		return rc;

	raw = lo | ((hi & 0x7) << 8);
	/* 11-bit signed value, 0.25 degC per LSB; report deci-degC. */
	*val = sign_extend32(raw, 10) * 25 / 10;
	return 0;
}

/*
 * The FG IBATT register has a small positive zero-current offset on this
 * device (about +80 mA with charging inhibited and the battery at rest), so
 * a 30 mA threshold misreports "Charging" while smb5 says "Not charging".
 * Use a 150 mA deadband: real charging/discharging currents are well above
 * this, while the idle offset is treated as "Not charging".
 */
#define FG_CURRENT_DEADBAND_UA	150000

static int fg_get_status(struct fg_chip *fg, int *val)
{
	struct power_supply *chg;
	union power_supply_propval pval;
	int rc, cur;

	/*
	 * Prefer the charger's state when it is available: the FG current has
	 * a positive zero offset and can read slightly positive while charging
	 * is inhibited.  Fall back to current direction when smb5 is absent.
	 */
	chg = power_supply_get_by_name("smb5");
	if (chg) {
		rc = power_supply_get_property(chg, POWER_SUPPLY_PROP_STATUS,
					       &pval);
		power_supply_put(chg);
		if (!rc) {
			*val = pval.intval;
			return 0;
		}
	}

	rc = fg_get_current(fg, &cur);
	if (rc)
		return rc;
	if (cur > FG_CURRENT_DEADBAND_UA)
		*val = POWER_SUPPLY_STATUS_CHARGING;
	else if (cur < -FG_CURRENT_DEADBAND_UA)
		*val = POWER_SUPPLY_STATUS_DISCHARGING;
	else
		*val = POWER_SUPPLY_STATUS_NOT_CHARGING;
	return 0;
}

static int fg_get_property(struct power_supply *psy,
			   enum power_supply_property psp,
			   union power_supply_propval *val)
{
	struct fg_chip *fg = power_supply_get_drvdata(psy);

	switch (psp) {
	case POWER_SUPPLY_PROP_PRESENT:
		val->intval = 1;
		return 0;
	case POWER_SUPPLY_PROP_STATUS:
		return fg_get_status(fg, &val->intval);
	case POWER_SUPPLY_PROP_CAPACITY:
		return fg_get_capacity(fg, &val->intval);
	case POWER_SUPPLY_PROP_VOLTAGE_NOW:
		return fg_get_voltage(fg, &val->intval);
	case POWER_SUPPLY_PROP_CURRENT_NOW:
		return fg_get_current(fg, &val->intval);
	case POWER_SUPPLY_PROP_TEMP:
		return fg_get_temp(fg, &val->intval);
	case POWER_SUPPLY_PROP_TECHNOLOGY:
		val->intval = POWER_SUPPLY_TECHNOLOGY_LIPO;
		return 0;
	case POWER_SUPPLY_PROP_HEALTH:
		val->intval = POWER_SUPPLY_HEALTH_GOOD;
		return 0;
	case POWER_SUPPLY_PROP_CHARGE_FULL_DESIGN:
	case POWER_SUPPLY_PROP_CHARGE_FULL:
		val->intval = FG_DESIGN_CAPACITY_UAH;
		return 0;
	case POWER_SUPPLY_PROP_ENERGY_FULL_DESIGN:
	case POWER_SUPPLY_PROP_ENERGY_FULL:
		val->intval = FG_DESIGN_ENERGY_UWH;
		return 0;
	case POWER_SUPPLY_PROP_CHARGE_NOW:
	case POWER_SUPPLY_PROP_ENERGY_NOW: {
		int soc, rc = fg_get_capacity(fg, &soc);
		if (rc)
			return rc;
		val->intval = (int)((s64)(psp == POWER_SUPPLY_PROP_CHARGE_NOW ?
			FG_DESIGN_CAPACITY_UAH : FG_DESIGN_ENERGY_UWH) * soc / 100);
		return 0;
	}
	case POWER_SUPPLY_PROP_VOLTAGE_MAX_DESIGN:
		val->intval = FG_VOLTAGE_MAX_DESIGN_UV;
		return 0;
	case POWER_SUPPLY_PROP_VOLTAGE_MIN_DESIGN:
		val->intval = FG_VOLTAGE_MIN_DESIGN_UV;
		return 0;
	default:
		return -EINVAL;
	}
}

static const enum power_supply_property fg_props[] = {
	POWER_SUPPLY_PROP_PRESENT,
	POWER_SUPPLY_PROP_STATUS,
	POWER_SUPPLY_PROP_CAPACITY,
	POWER_SUPPLY_PROP_VOLTAGE_NOW,
	POWER_SUPPLY_PROP_CURRENT_NOW,
	POWER_SUPPLY_PROP_TEMP,
	POWER_SUPPLY_PROP_TECHNOLOGY,
	POWER_SUPPLY_PROP_HEALTH,
	POWER_SUPPLY_PROP_CHARGE_FULL_DESIGN,
	POWER_SUPPLY_PROP_CHARGE_FULL,
	POWER_SUPPLY_PROP_CHARGE_NOW,
	POWER_SUPPLY_PROP_ENERGY_FULL_DESIGN,
	POWER_SUPPLY_PROP_ENERGY_FULL,
	POWER_SUPPLY_PROP_ENERGY_NOW,
	POWER_SUPPLY_PROP_VOLTAGE_MAX_DESIGN,
	POWER_SUPPLY_PROP_VOLTAGE_MIN_DESIGN,
};

static const struct power_supply_desc fg_desc = {
	.name		= "battery",
	.type		= POWER_SUPPLY_TYPE_BATTERY,
	.properties	= fg_props,
	.num_properties	= ARRAY_SIZE(fg_props),
	.get_property	= fg_get_property,
};

static void fg_update_work(struct work_struct *work)
{
	struct fg_chip *fg = container_of(to_delayed_work(work),
					  struct fg_chip, update_work);

	power_supply_changed(fg->psy);
	schedule_delayed_work(&fg->update_work, msecs_to_jiffies(10000));
}

static int fg_wait_soc_ready(struct fg_chip *fg, int timeout_ms)
{
	unsigned long deadline = jiffies + msecs_to_jiffies(timeout_ms);
	u8 sts;
	int rc;

	do {
		rc = fg_read_byte(fg, FG_INT_RT_STS, &sts);
		if (rc)
			return rc;
		if (sts & FG_SOC_READY_BIT)
			return 0;
		msleep(20);
	} while (time_before(jiffies, deadline));

	return -ETIMEDOUT;
}

static int fg_probe(struct platform_device *pdev)
{
	struct power_supply_config cfg = {};
	struct fg_chip *fg;
	u8 en, sts, alg, soc;
	u16 vb, ib;
	u8 tlo, thi;
	int rc;

	fg = devm_kzalloc(&pdev->dev, sizeof(*fg), GFP_KERNEL);
	if (!fg)
		return -ENOMEM;
	fg->dev = &pdev->dev;

	fg->regmap = dev_get_regmap(pdev->dev.parent, NULL);
	if (!fg->regmap)
		return dev_err_probe(fg->dev, -ENODEV,
				     "failed to locate parent PMIC regmap\n");

	rc = device_property_read_u32(fg->dev, "reg", &fg->base);
	if (rc)
		return dev_err_probe(fg->dev, rc, "missing reg base\n");

	/* Enable the FG algorithm if it is not running already. */
	rc = fg_read_byte(fg, FG_EN_CTL, &en);
	if (rc)
		return dev_err_probe(fg->dev, rc, "cannot read FG_EN_CTL\n");

	if (!(en & FG_ALGORITHM_EN_BIT)) {
		rc = fg_write_bits(fg, FG_EN_CTL, FG_ALGORITHM_EN_BIT,
				   FG_ALGORITHM_EN_BIT);
		if (rc)
			return dev_err_probe(fg->dev, rc,
					     "cannot enable FG algorithm\n");
	}

	rc = fg_read_byte(fg, FG_INT_RT_STS, &sts);
	if (rc)
		return dev_err_probe(fg->dev, rc, "cannot read FG_INT_RT_STS\n");

	if (!(sts & FG_SOC_READY_BIT)) {
		rc = fg_write_bits(fg, FG_RESTART, FG_RESTART_GO_BIT,
				   FG_RESTART_GO_BIT);
		if (rc)
			return dev_err_probe(fg->dev, rc,
					     "cannot restart FG algorithm\n");
		rc = fg_wait_soc_ready(fg, FG_SOC_READY_TIMEOUT_MS);
		fg_write_bits(fg, FG_RESTART, FG_RESTART_GO_BIT, 0);
		if (rc)
			dev_warn(fg->dev, "FG SOC_READY timed out\n");
	}

	rc = fg_dma_init(fg);
	if (rc)
		dev_warn(fg->dev, "FG DMA init failed rc=%d\n", rc);

	cfg.drv_data = fg;
	cfg.fwnode = dev_fwnode(fg->dev);

	fg->psy = devm_power_supply_register(fg->dev, &fg_desc, &cfg);
	if (IS_ERR(fg->psy))
		return dev_err_probe(fg->dev, PTR_ERR(fg->psy),
				     "failed to register battery power supply\n");

	platform_set_drvdata(pdev, fg);

	/* Debug dump of the raw register state. */
	fg_read_byte(fg, FG_ALG_STS, &alg);
	fg_read_soc_raw(fg, &soc);
	fg_read_checked(fg, FG_VBATT_LSB, FG_VBATT_LSB_CP, &vb);
	fg_read_checked(fg, FG_IBATT_LSB, FG_IBATT_LSB_CP, &ib);
	fg_read_byte(fg, FG_BATT_TEMP_LSB, &tlo);
	fg_read_byte(fg, FG_BATT_TEMP_MSB, &thi);
	dev_info(fg->dev,
		 "FG gen4 probed: base=0x%x en=0x%02x sts=0x%02x alg=0x%02x soc=0x%02x vbat=0x%04x ibat=0x%04x temp=0x%02x/0x%02x\n",
		 fg->base, en, sts, alg, soc, vb, ib, tlo, thi);

	mutex_init(&fg->sram_lock);
	INIT_DELAYED_WORK(&fg->update_work, fg_update_work);
	schedule_delayed_work(&fg->update_work, msecs_to_jiffies(10000));
	return 0;
}

static void fg_remove(struct platform_device *pdev)
{
	struct fg_chip *fg = platform_get_drvdata(pdev);

	cancel_delayed_work_sync(&fg->update_work);
}

static const struct of_device_id fg_match_table[] = {
	{ .compatible = "qcom,fg-gen4" },
	{ }
};
MODULE_DEVICE_TABLE(of, fg_match_table);

static struct platform_driver fg_driver = {
	.probe = fg_probe,
	.remove = fg_remove,
	.driver = {
		.name = "qcom-fg-gen4",
		.of_match_table = fg_match_table,
	},
};
module_platform_driver(fg_driver);

MODULE_DESCRIPTION("Minimal Qualcomm FG gen4 fuel gauge driver");
MODULE_LICENSE("GPL");
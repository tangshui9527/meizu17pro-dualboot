// SPDX-License-Identifier: GPL-2.0-only
/*
 * Minimal Qualcomm PM8150B SMB5 charger driver for the Meizu 17 Pro (m2091).
 *
 * The mainline kernel has no SMB5 driver.  This small driver exposes just
 * enough of the charger to make USB presence visible and to implement the
 * "soft bypass" charging mode used by the vendor's bypass-charging feature:
 *
 *   - "auto"           : normal charging (CHARGING_ENABLE_CMD = 1)
 *   - "inhibit-charge" : charging disabled (CHARGING_ENABLE_CMD = 0) while the
 *                        USB input stays active with a fixed ICL override, so
 *                        the system runs directly off VBUS without charging
 *                        the battery.
 *
 * SMB5 has no hardware bypass FET; "inhibit-charge" is the closest match.
 * Register offsets are taken from the downstream smb5-reg.h.
 */

#include <linux/bitops.h>
#include <linux/iio/consumer.h>
#include <linux/module.h>
#include <linux/of.h>
#include <linux/platform_device.h>
#include <linux/power_supply.h>
#include <linux/regmap.h>

#define SMB5_CHGR_STATUS1		0x1006
#define SMB5_CHGR_STATUS_MASK		GENMASK(2, 0)
#define SMB5_CHARGING_ENABLE_CMD	0x1042
#define SMB5_CHARGING_ENABLE_BIT	BIT(0)

#define SMB5_USBIN_INT_RT_STS		0x1310
#define SMB5_USBIN_PLUGIN_BIT		BIT(4)
#define SMB5_USBIN_CMD_IL		0x1340
#define SMB5_USBIN_SUSPEND_BIT		BIT(0)
#define SMB5_CMD_ICL_OVERRIDE		0x1342
#define SMB5_ICL_OVERRIDE_BIT		BIT(0)
#define SMB5_USBIN_ICL_OPTIONS		0x1366
#define SMB5_USBIN_MODE_CHG_BIT		BIT(0)
#define SMB5_USBIN_CURRENT_LIMIT	0x1370

/* Charger status enumeration (BATTERY_CHARGER_STATUS_1[2:0]) */
#define SMB5_CHG_INHIBIT		0
#define SMB5_CHG_TRICKLE		1
#define SMB5_CHG_PRE			2
#define SMB5_CHG_FULLON			3
#define SMB5_CHG_TAPER			4
#define SMB5_CHG_TERMINATE		5
#define SMB5_CHG_PAUSE			6
#define SMB5_CHG_DISABLE		7

#define SMB5_ICL_STEP_UA		50000
#define SMB5_ICL_MAX_STEPS		60	/* 3A on PM8150B */

struct smb5_chip {
	struct device *dev;
	struct regmap *regmap;
	u32 base;
	struct power_supply *psy;
	struct iio_channel *usbin_v;
	struct iio_channel *usbin_i;
	int bypass_icl_ua;
};

static int smb5_set_bypass(struct smb5_chip *c, bool on)
{
	int icl_raw, rc;

	if (!on) {
		/* Re-enable charging. */
		return regmap_update_bits(c->regmap,
					  SMB5_CHARGING_ENABLE_CMD,
					  SMB5_CHARGING_ENABLE_BIT,
					  SMB5_CHARGING_ENABLE_BIT);
	}

	/* 1. Stop charging (CHARGING_ENABLE_CMD bit0 = 0). */
	rc = regmap_update_bits(c->regmap,
				SMB5_CHARGING_ENABLE_CMD,
				SMB5_CHARGING_ENABLE_BIT, 0);
	if (rc)
		return rc;

	/* 2. Make sure the USB input is not suspended. */
	rc = regmap_update_bits(c->regmap, SMB5_USBIN_CMD_IL,
				SMB5_USBIN_SUSPEND_BIT, 0);
	if (rc)
		return rc;

	/* 3. Force a fixed input current limit so the system wins over the
	 *    battery (otherwise the charger may collapse VBUS).
	 */
	icl_raw = clamp(c->bypass_icl_ua / SMB5_ICL_STEP_UA, 0,
			SMB5_ICL_MAX_STEPS);
	rc = regmap_write(c->regmap, SMB5_USBIN_CURRENT_LIMIT,
			  icl_raw);
	if (rc)
		return rc;

	rc = regmap_update_bits(c->regmap, SMB5_USBIN_ICL_OPTIONS,
				SMB5_USBIN_MODE_CHG_BIT, 0);
	if (rc)
		return rc;

	return regmap_update_bits(c->regmap, SMB5_CMD_ICL_OVERRIDE,
				  SMB5_ICL_OVERRIDE_BIT, SMB5_ICL_OVERRIDE_BIT);
}

static int smb5_get_online(struct smb5_chip *c, int *online)
{
	unsigned int v;
	int rc;

	rc = regmap_read(c->regmap, SMB5_USBIN_INT_RT_STS, &v);
	if (rc)
		return rc;
	*online = !!(v & SMB5_USBIN_PLUGIN_BIT);
	return 0;
}

static int smb5_get_property(struct power_supply *psy,
			     enum power_supply_property psp,
			     union power_supply_propval *val)
{
	struct smb5_chip *c = power_supply_get_drvdata(psy);
	unsigned int v;
	int rc, online;

	switch (psp) {
	case POWER_SUPPLY_PROP_ONLINE:
		rc = smb5_get_online(c, &online);
		if (rc)
			return rc;
		val->intval = online;
		return 0;
	case POWER_SUPPLY_PROP_STATUS:
		rc = smb5_get_online(c, &online);
		if (rc)
			return rc;
		if (!online) {
			val->intval = POWER_SUPPLY_STATUS_DISCHARGING;
			return 0;
		}
		rc = regmap_read(c->regmap, SMB5_CHGR_STATUS1, &v);
		if (rc)
			return rc;
		switch (v & SMB5_CHGR_STATUS_MASK) {
		case SMB5_CHG_TRICKLE:
		case SMB5_CHG_PRE:
		case SMB5_CHG_FULLON:
		case SMB5_CHG_TAPER:
			val->intval = POWER_SUPPLY_STATUS_CHARGING;
			break;
		case SMB5_CHG_TERMINATE:
			val->intval = POWER_SUPPLY_STATUS_FULL;
			break;
		default:
			val->intval = POWER_SUPPLY_STATUS_NOT_CHARGING;
			break;
		}
		return 0;
	case POWER_SUPPLY_PROP_CHARGE_BEHAVIOUR:
		rc = regmap_read(c->regmap, SMB5_CHARGING_ENABLE_CMD,
				 &v);
		if (rc)
			return rc;
		val->intval = (v & SMB5_CHARGING_ENABLE_BIT) ?
			POWER_SUPPLY_CHARGE_BEHAVIOUR_AUTO :
			POWER_SUPPLY_CHARGE_BEHAVIOUR_INHIBIT_CHARGE;
		return 0;
	case POWER_SUPPLY_PROP_CURRENT_MAX:
		rc = regmap_read(c->regmap, SMB5_USBIN_CURRENT_LIMIT,
				 &v);
		if (rc)
			return rc;
		val->intval = v * SMB5_ICL_STEP_UA;
		return 0;
	case POWER_SUPPLY_PROP_VOLTAGE_NOW:
		if (IS_ERR_OR_NULL(c->usbin_v)) {
			val->intval = 0;
			return 0;
		}
		return iio_read_channel_processed(c->usbin_v, &val->intval);
	default:
		return -EINVAL;
	}
}

static int smb5_set_property(struct power_supply *psy,
			     enum power_supply_property psp,
			     const union power_supply_propval *val)
{
	struct smb5_chip *c = power_supply_get_drvdata(psy);

	switch (psp) {
	case POWER_SUPPLY_PROP_CHARGE_BEHAVIOUR:
		switch (val->intval) {
		case POWER_SUPPLY_CHARGE_BEHAVIOUR_AUTO:
			return smb5_set_bypass(c, false);
		case POWER_SUPPLY_CHARGE_BEHAVIOUR_INHIBIT_CHARGE:
			return smb5_set_bypass(c, true);
		default:
			return -EINVAL;
		}
	case POWER_SUPPLY_PROP_CURRENT_MAX: {
		int raw = clamp(val->intval / SMB5_ICL_STEP_UA, 0,
				SMB5_ICL_MAX_STEPS);

		return regmap_write(c->regmap,
				    SMB5_USBIN_CURRENT_LIMIT, raw);
	}
	default:
		return -EINVAL;
	}
}

static int smb5_property_is_writeable(struct power_supply *psy,
				      enum power_supply_property psp)
{
	switch (psp) {
	case POWER_SUPPLY_PROP_CHARGE_BEHAVIOUR:
	case POWER_SUPPLY_PROP_CURRENT_MAX:
		return 1;
	default:
		return 0;
	}
}

static const enum power_supply_property smb5_props[] = {
	POWER_SUPPLY_PROP_ONLINE,
	POWER_SUPPLY_PROP_STATUS,
	POWER_SUPPLY_PROP_CHARGE_BEHAVIOUR,
	POWER_SUPPLY_PROP_CURRENT_MAX,
	POWER_SUPPLY_PROP_VOLTAGE_NOW,
};

static const struct power_supply_desc smb5_desc = {
	.name			= "smb5",
	.type			= POWER_SUPPLY_TYPE_USB,
	.properties		= smb5_props,
	.num_properties		= ARRAY_SIZE(smb5_props),
	.get_property		= smb5_get_property,
	.set_property		= smb5_set_property,
	.property_is_writeable	= smb5_property_is_writeable,
	.charge_behaviours	= BIT(POWER_SUPPLY_CHARGE_BEHAVIOUR_AUTO) |
				  BIT(POWER_SUPPLY_CHARGE_BEHAVIOUR_INHIBIT_CHARGE),
};

static int smb5_probe(struct platform_device *pdev)
{
	struct power_supply_config cfg = {};
	struct smb5_chip *c;
	int rc;

	c = devm_kzalloc(&pdev->dev, sizeof(*c), GFP_KERNEL);
	if (!c)
		return -ENOMEM;
	c->dev = &pdev->dev;

	c->regmap = dev_get_regmap(pdev->dev.parent, NULL);
	if (!c->regmap)
		return dev_err_probe(c->dev, -ENODEV,
				     "failed to locate parent PMIC regmap\n");

	rc = device_property_read_u32(c->dev, "reg", &c->base);
	if (rc)
		return dev_err_probe(c->dev, rc, "missing reg base\n");

	c->usbin_v = devm_iio_channel_get(c->dev, "usbin_v");
	if (IS_ERR(c->usbin_v)) {
		dev_warn(c->dev, "no usbin_v IIO channel: %ld\n",
			 PTR_ERR(c->usbin_v));
		c->usbin_v = NULL;
	}
	c->usbin_i = devm_iio_channel_get(c->dev, "usbin_i");
	if (IS_ERR(c->usbin_i))
		c->usbin_i = NULL;

	c->bypass_icl_ua = 2000000;


	cfg.drv_data = c;
	cfg.fwnode = dev_fwnode(c->dev);

	c->psy = devm_power_supply_register(c->dev, &smb5_desc, &cfg);
	if (IS_ERR(c->psy))
		return dev_err_probe(c->dev, PTR_ERR(c->psy),
				     "failed to register smb5 power supply\n");

	platform_set_drvdata(pdev, c);
	dev_info(c->dev, "PM8150B SMB5 charger probed (base 0x%x)\n", c->base);
	return 0;
}

static const struct of_device_id smb5_match_table[] = {
	{ .compatible = "qcom,pm8150b-smb5" },
	{ }
};
MODULE_DEVICE_TABLE(of, smb5_match_table);

static struct platform_driver smb5_driver = {
	.probe = smb5_probe,
	.driver = {
		.name = "qcom-pm8150b-smb5",
		.of_match_table = smb5_match_table,
	},
};
module_platform_driver(smb5_driver);

MODULE_DESCRIPTION("Minimal Qualcomm PM8150B SMB5 charger driver");
MODULE_LICENSE("GPL");
MODULE_IMPORT_NS("IIO_CONSUMER");
// SPDX-License-Identifier: GPL-2.0+
/*
 * Meizu 17 Pro (m2091) 1080x2340 AMOLED DSI command-mode panel with DSC.
 *
 * Panel driver written from the stock Flyme runtime device tree node
 * "qcom,mdss_dsi_meizu_amoled_cmd" (1080x2340, 4 lanes, cmd mode,
 * DSC 1.1 with two 540x30 slices per packet, 8bpc/8bpp, block prediction,
 * DCS backlight 1..1023, reset via PM8150 GPIO3, TE via TLMM GPIO66).
 * 90 Hz mode first; 60/120 Hz timing switch can be added later.
 */

#include <linux/backlight.h>
#include <linux/delay.h>
#include <linux/gpio/consumer.h>
#include <linux/module.h>
#include <linux/of.h>
#include <linux/regulator/consumer.h>

#include <drm/display/drm_dsc.h>
#include <drm/drm_mipi_dsi.h>
#include <drm/drm_modes.h>
#include <drm/drm_panel.h>
#include <video/mipi_display.h>

#define MEIZU_CMD_MAX_LEN 130

struct meizu_cmd {
	u8 type;
	u8 wait_ms;
	u8 len;
	u8 data[MEIZU_CMD_MAX_LEN];
};

#define to_meizu_panel(p) container_of(p, struct meizu_panel, panel)

struct meizu_panel {
	struct drm_panel panel;
	struct mipi_dsi_device *dsi;
	struct drm_dsc_config dsc;
	struct gpio_desc *reset;
	struct regulator *vddio, *vdd, *vddi, *vci, *vddd;
	struct backlight_device *bl;
	bool prepared, enabled;
};

static int meizu_bl_update(struct backlight_device *bl);

static const struct meizu_cmd on_cmds_90hz[] = {
	{ .type = 0x39, .wait_ms = 0, .len = 2, .data = { 0x9d, 0x01 } },
	{ .type = 0x39, .wait_ms = 0, .len = 129, .data = { 0x9e, 0x11, 0x00, 0x00, 0x89, 0x30, 0x80, 0x09, 0x24, 0x04, 0x38, 0x00, 0x1e, 0x02, 0x1c, 0x02, 0x1c, 0x02, 0x00, 0x02, 0x0e, 0x00, 0x20, 0x02, 0xe3, 0x00, 0x07, 0x00, 0x0c, 0x03, 0x50, 0x03, 0x64, 0x18, 0x00, 0x10, 0xf0, 0x03, 0x0c, 0x20, 0x00, 0x06, 0x0b, 0x0b, 0x33, 0x0e, 0x1c, 0x2a, 0x38, 0x46, 0x54, 0x62, 0x69, 0x70, 0x77, 0x79, 0x7b, 0x7d, 0x7e, 0x01, 0x02, 0x01, 0x00, 0x09, 0x40, 0x09, 0xbe, 0x19, 0xfc, 0x19, 0xfa, 0x19, 0xf8, 0x1a, 0x38, 0x1a, 0x78, 0x1a, 0xb6, 0x2a, 0xf6, 0x2b, 0x34, 0x2b, 0x74, 0x3b, 0x74, 0x6b, 0xf4, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 } },
	{ .type = 0x15, .wait_ms = 20, .len = 2, .data = { 0x11, 0x00 } },
	{ .type = 0x39, .wait_ms = 0, .len = 3, .data = { 0xc2, 0x0d, 0x2f } },
	{ .type = 0x39, .wait_ms = 0, .len = 3, .data = { 0xf0, 0x5a, 0x5a } },
	{ .type = 0x39, .wait_ms = 0, .len = 2, .data = { 0x60, 0x10 } },
	{ .type = 0x39, .wait_ms = 0, .len = 2, .data = { 0xb0, 0x01 } },
	{ .type = 0x39, .wait_ms = 0, .len = 4, .data = { 0xe4, 0x93, 0x6d, 0x8c } },
	{ .type = 0x39, .wait_ms = 0, .len = 15, .data = { 0xe9, 0x11, 0x75, 0x93, 0x6d, 0x8c, 0x4b, 0x17, 0xac, 0x4b, 0x17, 0xac, 0x00, 0x19, 0x19 } },
	{ .type = 0x39, .wait_ms = 0, .len = 2, .data = { 0xb0, 0x02 } },
	{ .type = 0x39, .wait_ms = 0, .len = 5, .data = { 0xec, 0x02, 0xc3, 0xc2, 0x42 } },
	{ .type = 0x39, .wait_ms = 0, .len = 2, .data = { 0xb0, 0x0d } },
	{ .type = 0x39, .wait_ms = 0, .len = 2, .data = { 0xec, 0x19 } },
	{ .type = 0x39, .wait_ms = 0, .len = 2, .data = { 0xb0, 0x11 } },
	{ .type = 0x39, .wait_ms = 0, .len = 2, .data = { 0xd7, 0x00 } },
	{ .type = 0x15, .wait_ms = 0, .len = 2, .data = { 0x35, 0x00 } },
	{ .type = 0x39, .wait_ms = 0, .len = 5, .data = { 0x2a, 0x00, 0x00, 0x04, 0x37 } },
	{ .type = 0x39, .wait_ms = 0, .len = 5, .data = { 0x2b, 0x00, 0x00, 0x09, 0x23 } },
	{ .type = 0x15, .wait_ms = 0, .len = 2, .data = { 0xb0, 0x05 } },
	{ .type = 0x15, .wait_ms = 0, .len = 2, .data = { 0xb7, 0x93 } },
	{ .type = 0x15, .wait_ms = 0, .len = 2, .data = { 0x53, 0x20 } },
	{ .type = 0x39, .wait_ms = 0, .len = 3, .data = { 0x51, 0x00, 0x00 } },
	{ .type = 0x15, .wait_ms = 0, .len = 2, .data = { 0x81, 0x92 } },
	{ .type = 0x15, .wait_ms = 0, .len = 2, .data = { 0xb0, 0x01 } },
	{ .type = 0x39, .wait_ms = 0, .len = 22, .data = { 0xb1, 0xc5, 0x07, 0x05, 0x44, 0xf0, 0x13, 0x06, 0x07, 0xd1, 0x4a, 0xf6, 0xe6, 0xca, 0x0d, 0xd6, 0xff, 0xf0, 0x18, 0xff, 0xff, 0xff } },
	{ .type = 0x15, .wait_ms = 0, .len = 2, .data = { 0xb0, 0x16 } },
	{ .type = 0x39, .wait_ms = 0, .len = 22, .data = { 0xb1, 0xff, 0x09, 0x06, 0x00, 0xf2, 0x0b, 0x05, 0x08, 0xd9, 0x00, 0xf7, 0xe4, 0xff, 0x10, 0xcf, 0xff, 0xf1, 0x10, 0xff, 0xff, 0xff } },
	{ .type = 0x15, .wait_ms = 0, .len = 2, .data = { 0xb0, 0x2b } },
	{ .type = 0x39, .wait_ms = 0, .len = 22, .data = { 0xb1, 0xe0, 0x00, 0x00, 0x18, 0xff, 0x00, 0x06, 0x07, 0xca, 0x20, 0xff, 0xea, 0xdc, 0x05, 0xce, 0xff, 0xf6, 0x00, 0xff, 0xff, 0xff } },
	{ .type = 0x15, .wait_ms = 20, .len = 2, .data = { 0xb1, 0x00 } },
	{ .type = 0x39, .wait_ms = 120, .len = 3, .data = { 0xf0, 0xa5, 0xa5 } },
	{ .type = 0x05, .wait_ms = 0, .len = 1, .data = { 0x29 } },
};

static const struct meizu_cmd off_cmds[] = {
	{ .type = 0x05, .wait_ms = 20, .len = 1, .data = { 0x28 } },
	{ .type = 0x05, .wait_ms = 120, .len = 1, .data = { 0x10 } },
};

/* Send one vendor command with the same DCS packet type as stock. */
static int meizu_send_cmd(struct mipi_dsi_device *dsi,
			  const struct meizu_cmd *cmd)
{
	struct mipi_dsi_msg msg = {
		.channel = 0,
		.type = cmd->type,
		.tx_buf = cmd->data,
		.tx_len = cmd->len,
	};
	int ret = dsi->host->ops->transfer(dsi->host, &msg);

	if (ret < 0) {
		dev_err(&dsi->dev, "DSI cmd 0x%02x failed: %d\n",
			cmd->data[0], ret);
		return ret;
	}
	return 0;
}

static int meizu_send_seq(struct mipi_dsi_device *dsi,
			  const struct meizu_cmd *seq, unsigned int n)
{
	unsigned int i;
	int ret;

	for (i = 0; i < n; i++) {
		ret = meizu_send_cmd(dsi, &seq[i]);
		if (ret)
			return ret;
		if (seq[i].wait_ms)
			msleep(seq[i].wait_ms);
	}
	return 0;
}

static int meizu_panel_prepare(struct drm_panel *panel)
{
	struct meizu_panel *ctx = to_meizu_panel(panel);
	int ret;

	if (ctx->prepared)
		return 0;

	/* rail order per stock panel-supply-entries 0..4 */
	ret = regulator_enable(ctx->vddio);
	if (ret)
		return ret;
	ret = regulator_enable(ctx->vdd);
	if (ret)
		goto err_vddio;
	ret = regulator_enable(ctx->vddi);
	if (ret)
		goto err_vdd;
	ret = regulator_enable(ctx->vci);
	if (ret)
		goto err_vddi;
	msleep(1);
	ret = regulator_enable(ctx->vddd);
	if (ret)
		goto err_vci;
	usleep_range(10000, 11000);

	/* stock reset-sequence: low 30ms, high 10ms before LP11 init */
	gpiod_set_value_cansleep(ctx->reset, 1);
	msleep(30);
	gpiod_set_value_cansleep(ctx->reset, 0);
	msleep(10);

	ctx->prepared = true;
	return 0;

err_vci:
	regulator_disable(ctx->vci);
err_vddi:
	regulator_disable(ctx->vddi);
err_vdd:
	regulator_disable(ctx->vdd);
err_vddio:
	regulator_disable(ctx->vddio);
	return ret;
}

static int meizu_panel_unprepare(struct drm_panel *panel)
{
	struct meizu_panel *ctx = to_meizu_panel(panel);

	if (!ctx->prepared)
		return 0;

	gpiod_set_value_cansleep(ctx->reset, 1);
	msleep(10);

	regulator_disable(ctx->vddd);
	regulator_disable(ctx->vci);
	regulator_disable(ctx->vddi);
	regulator_disable(ctx->vdd);
	regulator_disable(ctx->vddio);

	ctx->prepared = false;
	return 0;
}

static int meizu_panel_enable(struct drm_panel *panel)
{
	struct meizu_panel *ctx = to_meizu_panel(panel);
	int ret;

	if (ctx->enabled)
		return 0;

	ret = meizu_send_seq(ctx->dsi, on_cmds_90hz,
			     ARRAY_SIZE(on_cmds_90hz));
	if (ret)
		return ret;

	/* on_cmds contains DCS 0x51 with brightness=0; restore the current
	 * backlight level so DPMS off/on does not leave the panel black.
	 */
	if (ctx->bl)
		meizu_bl_update(ctx->bl);

	ctx->enabled = true;
	return 0;
}

static int meizu_panel_disable(struct drm_panel *panel)
{
	struct meizu_panel *ctx = to_meizu_panel(panel);
	int ret;

	if (!ctx->enabled)
		return 0;

	ret = meizu_send_seq(ctx->dsi, off_cmds, ARRAY_SIZE(off_cmds));

	ctx->enabled = false;
	return ret;
}

static const struct drm_display_mode meizu_mode_90hz = {
	.clock = 251160,
	.hdisplay = 1080,
	.hsync_start = 1082,
	.hsync_end = 1086,
	.htotal = 1186,
	.vdisplay = 2340,
	.vsync_start = 2342,
	.vsync_end = 2350,
	.vtotal = 2353,
	.type = DRM_MODE_TYPE_DRIVER | DRM_MODE_TYPE_PREFERRED,
};

static int meizu_panel_get_modes(struct drm_panel *panel,
				 struct drm_connector *connector)
{
	struct drm_display_mode *mode;

	mode = drm_mode_duplicate(connector->dev, &meizu_mode_90hz);
	if (!mode)
		return -ENOMEM;

	drm_mode_set_name(mode);
	drm_mode_probed_add(connector, mode);

	connector->display_info.width_mm = 70;
	connector->display_info.height_mm = 152;
	connector->display_info.bpc = 8;

	return 1;
}

static const struct drm_panel_funcs meizu_panel_funcs = {
	.prepare = meizu_panel_prepare,
	.unprepare = meizu_panel_unprepare,
	.enable = meizu_panel_enable,
	.disable = meizu_panel_disable,
	.get_modes = meizu_panel_get_modes,
};

static int meizu_bl_update(struct backlight_device *bl)
{
	struct meizu_panel *ctx = bl_get_data(bl);
	u16 level = backlight_get_brightness(bl);
	u8 payload[2] = { (level >> 8) & 0x03, level & 0xff };

	/* DCS 0x51 (WRITE_DISPLAY_BRIGHTNESS), 16-bit, max 0x3ff */
	int ret = mipi_dsi_dcs_write(ctx->dsi, 0x51, payload, 2);
	return ret < 0 ? ret : 0;
}

static const struct backlight_ops meizu_bl_ops = {
	.update_status = meizu_bl_update,
};

static int meizu_panel_probe(struct mipi_dsi_device *dsi)
{
	struct meizu_panel *ctx;
	struct backlight_device *bl;
	struct backlight_properties bl_props = {
		.type = BACKLIGHT_RAW,
		.brightness = 102,
		.max_brightness = 1023,
	};
	int ret;

	ctx = devm_drm_panel_alloc(&dsi->dev, struct meizu_panel, panel,
				   &meizu_panel_funcs, DRM_MODE_CONNECTOR_DSI);
	if (IS_ERR(ctx))
		return PTR_ERR(ctx);

	ctx->dsi = dsi;
	mipi_dsi_set_drvdata(dsi, ctx);

	dsi->lanes = 4;
	dsi->format = MIPI_DSI_FMT_RGB888;
	dsi->mode_flags = MIPI_DSI_MODE_LPM |
			  MIPI_DSI_MODE_DSC_ALL_SLICES_IN_PKT;

	ctx->vddio = devm_regulator_get(&dsi->dev, "vddio");
	if (IS_ERR(ctx->vddio))
		return PTR_ERR(ctx->vddio);
	ctx->vdd = devm_regulator_get(&dsi->dev, "vdd");
	if (IS_ERR(ctx->vdd))
		return PTR_ERR(ctx->vdd);
	ctx->vddi = devm_regulator_get(&dsi->dev, "vddi");
	if (IS_ERR(ctx->vddi))
		return PTR_ERR(ctx->vddi);
	ctx->vci = devm_regulator_get(&dsi->dev, "vci");
	if (IS_ERR(ctx->vci))
		return PTR_ERR(ctx->vci);
	ctx->vddd = devm_regulator_get(&dsi->dev, "vddd");
	if (IS_ERR(ctx->vddd))
		return PTR_ERR(ctx->vddd);

	ctx->reset = devm_gpiod_get(&dsi->dev, "reset", GPIOD_OUT_HIGH);
	if (IS_ERR(ctx->reset)) {
		ret = PTR_ERR(ctx->reset);
		dev_err(&dsi->dev, "failed to get reset gpio: %d\n", ret);
		return ret;
	}

	/* DSC 1.1: 2x (540x30) slices per packet, 8bpp/8bpc, block prediction */
	ctx->dsc.pic_width = 1080;
	ctx->dsc.pic_height = 2340;
	ctx->dsc.slice_width = 540;
	ctx->dsc.slice_height = 30;
	ctx->dsc.slice_count = 2;
	ctx->dsc.bits_per_pixel = 8 << 4;
	ctx->dsc.bits_per_component = 8;
	ctx->dsc.block_pred_enable = true;
	dsi->dsc = &ctx->dsc;

	bl = devm_backlight_device_register(&dsi->dev, "meizu-m2091-backlight",
					    &dsi->dev, ctx, &meizu_bl_ops,
					    &bl_props);
	if (IS_ERR(bl)) {
		ret = PTR_ERR(bl);
		dev_err(&dsi->dev, "failed to register backlight: %d\n", ret);
		return ret;
	}
	ctx->bl = bl;

	drm_panel_add(&ctx->panel);

	ret = mipi_dsi_attach(dsi);
	if (ret) {
		drm_panel_remove(&ctx->panel);
		dev_err(&dsi->dev, "failed to attach to dsi host: %d\n", ret);
		return ret;
	}

	return 0;
}

static void meizu_panel_remove(struct mipi_dsi_device *dsi)
{
	struct meizu_panel *ctx = mipi_dsi_get_drvdata(dsi);

	mipi_dsi_detach(dsi);
	drm_panel_remove(&ctx->panel);
}

static const struct of_device_id meizu_panel_of_match[] = {
	{ .compatible = "meizu,m2091-amoled" },
	{ }
};
MODULE_DEVICE_TABLE(of, meizu_panel_of_match);

static struct mipi_dsi_driver meizu_panel_driver = {
	.driver = {
		.name = "panel-meizu-m2091",
		.of_match_table = meizu_panel_of_match,
	},
	.probe = meizu_panel_probe,
	.remove = meizu_panel_remove,
};
module_mipi_dsi_driver(meizu_panel_driver);

MODULE_AUTHOR("Doubao <ai@doubao.com>");
MODULE_DESCRIPTION("Meizu 17 Pro (m2091) AMOLED DSI panel driver (DSC cmd mode)");
MODULE_LICENSE("GPL");

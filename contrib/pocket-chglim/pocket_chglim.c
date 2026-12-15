// SPDX-License-Identifier: GPL-2.0-only
/*
 * pocket_chglim - charge on/off switch for Qualcomm pmic_glink batteries.
 *
 * The ADSP firmware behind qcom_battmgr accepts a fast-charge-current limit
 * (battery property 10). The mainline driver does not expose it; this module
 * does, as the standard power_supply "charge_behaviour" attribute:
 *
 *   auto            restore the charge current read at load time
 *   inhibit-charge  write 0 uA (charging stops, the USB input keeps powering the system)
 *
 * Safety: inhibit-charge expires after hold_timeout_s unless it is written again
 * (dead-man), and unloading the module restores charging.
 *
 * It joins the pmic_glink BATTMGR owner as a second client beside qcom_battmgr.
 */
#include <linux/completion.h>
#include <linux/delay.h>
#include <linux/device.h>
#include <linux/module.h>
#include <linux/mutex.h>
#include <linux/platform_device.h>
#include <linux/power_supply.h>
#include <linux/soc/qcom/pmic_glink.h>
#include <linux/workqueue.h>

#define BATTMGR_BAT_PROPERTY_GET	0x30
#define BATTMGR_BAT_PROPERTY_SET	0x31
#define BATT_CHG_CTRL_LIM		10
#define BATT_CHG_CTRL_LIM_MAX		11

#define APPLY_POLLS	10
#define APPLY_POLL_MS	300

struct prop_req {
	struct pmic_glink_hdr hdr;
	__le32 battery;
	__le32 property;
	__le32 value;
};

static unsigned int hold_timeout_s = 300;
module_param(hold_timeout_s, uint, 0644);
MODULE_PARM_DESC(hold_timeout_s, "inhibit-charge expires after this many seconds unless rewritten (0 = never)");

static unsigned int restore_ua;
module_param(restore_ua, uint, 0444);
MODULE_PARM_DESC(restore_ua, "charge current restored by 'auto' (0 = value read at load)");

static bool dry_run;
module_param(dry_run, bool, 0444);
MODULE_PARM_DESC(dry_run, "load and read only; never write to the firmware");

static bool held;
module_param(held, bool, 0444);
static int last_err;
module_param(last_err, int, 0444);
static unsigned int orig_ua;
module_param(orig_ua, uint, 0444);
static unsigned int max_ua;
module_param(max_ua, uint, 0444);

static DEFINE_MUTEX(lock);
static DECLARE_COMPLETION(ack);
static struct pmic_glink_client *client;
static struct platform_device *pdev;
static struct power_supply *psy;
static struct delayed_work deadman;
static struct delayed_work reapply;
static bool ready;
static u8 rx[64];
static size_t rx_len;
static u32 want_opcode;
static u32 want_prop;

static unsigned int restore_value(void)
{
	return restore_ua ?: (orig_ua ?: max_ua);
}

/* runs in the pmic_glink rpmsg callback (atomic): copy and complete only */
static void chglim_cb(const void *data, size_t len, void *priv)
{
	const struct pmic_glink_hdr *h = data;
	const __le32 *p = (const void *)(h + 1);

	if (len < sizeof(*h) + 3 * sizeof(__le32) ||
	    le32_to_cpu(h->opcode) != READ_ONCE(want_opcode) ||
	    le32_to_cpu(p[0]) != READ_ONCE(want_prop))
		return;

	rx_len = min(len, sizeof(rx));
	memcpy(rx, data, rx_len);
	complete(&ack);
}

static void chglim_pdr(void *priv, int state)
{
	/* firmware (re)started: re-assert a held state once it is back */
	if (READ_ONCE(ready) && READ_ONCE(held))
		schedule_delayed_work(&reapply, 5 * HZ);
}

/* one request/response; caller holds @lock. Returns the firmware result code or -errno. */
static int xfer(u32 opcode, u32 prop, u32 value, u32 *out)
{
	struct prop_req req = {
		.hdr.owner = cpu_to_le32(PMIC_GLINK_OWNER_BATTMGR),
		.hdr.type = cpu_to_le32(PMIC_GLINK_REQ_RESP),
		.hdr.opcode = cpu_to_le32(opcode),
		.property = cpu_to_le32(prop),
		.value = cpu_to_le32(value),
	};
	const __le32 *p = (const void *)(rx + sizeof(struct pmic_glink_hdr));
	int ret;

	WRITE_ONCE(want_opcode, opcode);
	WRITE_ONCE(want_prop, prop);
	rx_len = 0;
	reinit_completion(&ack);

	ret = pmic_glink_send(client, &req, sizeof(req));
	if (ret)
		return ret;
	if (!wait_for_completion_timeout(&ack, 2 * HZ))
		return -ETIMEDOUT;
	if (le32_to_cpu(p[2]))
		return -EIO;
	if (out)
		*out = le32_to_cpu(p[1]);
	return 0;
}

/* write the charge current and wait until the firmware reports it (async apply) */
static int apply_fcc(u32 ua)
{
	u32 v;
	int i, ret;

	if (dry_run) {
		pr_info("dry_run: would set charge current to %u uA\n", ua);
		return 0;
	}
	ret = xfer(BATTMGR_BAT_PROPERTY_SET, BATT_CHG_CTRL_LIM, ua, NULL);
	if (ret)
		return ret;
	for (i = 0; i < APPLY_POLLS; i++) {
		msleep(APPLY_POLL_MS);
		if (!xfer(BATTMGR_BAT_PROPERTY_GET, BATT_CHG_CTRL_LIM, 0, &v) && v == ua)
			return 0;
	}
	return -EIO;
}

static int chglim_hold(void)
{
	int ret = 0;

	mutex_lock(&lock);
	if (!held) {
		ret = apply_fcc(0);
		last_err = ret;
		if (ret) {
			pr_err("inhibit-charge failed: %d\n", ret);
			goto out;
		}
		held = true;
		pr_info("charging inhibited\n");
	} else if (!dry_run) {
		/* refresh: the firmware may have changed the current on its own */
		u32 v;

		if (!xfer(BATTMGR_BAT_PROPERTY_GET, BATT_CHG_CTRL_LIM, 0, &v) && v) {
			pr_warn("firmware restored charge current to %u uA; inhibiting again\n", v);
			ret = apply_fcc(0);
			last_err = ret;
			if (ret) {
				held = false;
				goto out;
			}
		}
	}
	if (hold_timeout_s)
		mod_delayed_work(system_wq, &deadman, hold_timeout_s * HZ);
out:
	mutex_unlock(&lock);
	return ret;
}

static int chglim_release(void)
{
	int ret = 0;

	mutex_lock(&lock);
	cancel_delayed_work(&deadman);
	if (held) {
		ret = apply_fcc(restore_value());
		last_err = ret;
		if (ret)
			pr_err("restoring charge current failed: %d\n", ret);
		else {
			held = false;
			pr_info("charging allowed\n");
		}
	}
	mutex_unlock(&lock);
	return ret;
}

static void deadman_fn(struct work_struct *w)
{
	pr_warn("inhibit-charge not refreshed for %us, allowing charge\n", hold_timeout_s);
	chglim_release();
}

static void reapply_fn(struct work_struct *w)
{
	mutex_lock(&lock);
	if (held && apply_fcc(0))
		pr_err("re-applying inhibit-charge after firmware restart failed\n");
	mutex_unlock(&lock);
}

static const enum power_supply_property chglim_props[] = {
	POWER_SUPPLY_PROP_CHARGE_BEHAVIOUR,
};

static int chglim_get_property(struct power_supply *p, enum power_supply_property psp,
			       union power_supply_propval *val)
{
	if (psp != POWER_SUPPLY_PROP_CHARGE_BEHAVIOUR)
		return -EINVAL;
	val->intval = READ_ONCE(held) ? POWER_SUPPLY_CHARGE_BEHAVIOUR_INHIBIT_CHARGE
				      : POWER_SUPPLY_CHARGE_BEHAVIOUR_AUTO;
	return 0;
}

static int chglim_set_property(struct power_supply *p, enum power_supply_property psp,
			       const union power_supply_propval *val)
{
	if (psp != POWER_SUPPLY_PROP_CHARGE_BEHAVIOUR)
		return -EINVAL;
	switch (val->intval) {
	case POWER_SUPPLY_CHARGE_BEHAVIOUR_INHIBIT_CHARGE:
		return chglim_hold();
	case POWER_SUPPLY_CHARGE_BEHAVIOUR_AUTO:
		return chglim_release();
	default:
		return -EINVAL;
	}
}

static int chglim_is_writeable(struct power_supply *p, enum power_supply_property psp)
{
	return psp == POWER_SUPPLY_PROP_CHARGE_BEHAVIOUR;
}

static const struct power_supply_desc chglim_desc = {
	.name = "pocket-chglim",
	.type = POWER_SUPPLY_TYPE_UNKNOWN,
	.charge_behaviours = BIT(POWER_SUPPLY_CHARGE_BEHAVIOUR_AUTO) |
			     BIT(POWER_SUPPLY_CHARGE_BEHAVIOUR_INHIBIT_CHARGE),
	.properties = chglim_props,
	.num_properties = ARRAY_SIZE(chglim_props),
	.get_property = chglim_get_property,
	.set_property = chglim_set_property,
	.property_is_writeable = chglim_is_writeable,
};

static int __init chglim_init(void)
{
	struct power_supply *bat;
	struct device *auxdev, *pgdev;
	int ret;

	bat = power_supply_get_by_name("qcom-battmgr-bat");
	if (!bat)
		return -ENODEV;
	auxdev = bat->dev.parent;
	pgdev = auxdev ? auxdev->parent : NULL;
	power_supply_put(bat);
	if (!pgdev)
		return -ENODEV;

	INIT_DELAYED_WORK(&deadman, deadman_fn);
	INIT_DELAYED_WORK(&reapply, reapply_fn);

	pdev = platform_device_alloc("pocket-chglim", PLATFORM_DEVID_NONE);
	if (!pdev)
		return -ENOMEM;
	pdev->dev.parent = pgdev;
	ret = platform_device_add(pdev);
	if (ret) {
		platform_device_put(pdev);
		return ret;
	}

	client = devm_pmic_glink_client_alloc(&pdev->dev, PMIC_GLINK_OWNER_BATTMGR,
					      chglim_cb, chglim_pdr, NULL);
	if (IS_ERR(client)) {
		ret = PTR_ERR(client);
		goto err_dev;
	}
	pmic_glink_client_register(client);

	/* the firmware must know the property, otherwise refuse to load */
	mutex_lock(&lock);
	ret = xfer(BATTMGR_BAT_PROPERTY_GET, BATT_CHG_CTRL_LIM, 0, &orig_ua);
	if (!ret)
		ret = xfer(BATTMGR_BAT_PROPERTY_GET, BATT_CHG_CTRL_LIM_MAX, 0, &max_ua);
	mutex_unlock(&lock);
	if (ret) {
		pr_err("firmware does not answer charge-current properties (%d)\n", ret);
		ret = -EOPNOTSUPP;
		goto err_dev;
	}
	if (!restore_value()) {
		pr_err("no usable charge current to restore (read %u, max %u)\n", orig_ua, max_ua);
		ret = -EINVAL;
		goto err_dev;
	}
	if (!orig_ua) {
		/* charging was left inhibited (e.g. by a previous run): un-stick it */
		pr_warn("charge current reads 0 at load; restoring %u uA\n", restore_value());
		mutex_lock(&lock);
		ret = apply_fcc(restore_value());
		mutex_unlock(&lock);
		if (ret) {
			ret = -EIO;
			goto err_dev;
		}
	}

	psy = power_supply_register(&pdev->dev, &chglim_desc, NULL);
	if (IS_ERR(psy)) {
		ret = PTR_ERR(psy);
		goto err_dev;
	}
	WRITE_ONCE(ready, true);
	pr_info("ready: charge current %u uA (max %u), hold timeout %us%s\n",
		orig_ua, max_ua, hold_timeout_s, dry_run ? ", DRY RUN" : "");
	return 0;

err_dev:
	platform_device_unregister(pdev);
	return ret;
}

static void __exit chglim_exit(void)
{
	WRITE_ONCE(ready, false);
	power_supply_unregister(psy);
	cancel_delayed_work_sync(&deadman);
	cancel_delayed_work_sync(&reapply);
	mutex_lock(&lock);
	if (held) {
		if (apply_fcc(restore_value()))
			pr_err("could not restore charge current on unload; run: battery-limit allow\n");
		else
			pr_info("charging allowed\n");
	}
	mutex_unlock(&lock);
	platform_device_unregister(pdev);
}

module_init(chglim_init);
module_exit(chglim_exit);
MODULE_DESCRIPTION("charge_behaviour switch for Qualcomm pmic_glink batteries");
MODULE_LICENSE("GPL");

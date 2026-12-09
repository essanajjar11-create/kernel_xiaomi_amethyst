// SPDX-License-Identifier: GPL-2.0
/* Sina Kernel status node: /sys/kernel/sina/{version,features} */
#include <linux/init.h>
#include <linux/kobject.h>
#include <linux/sysfs.h>

#define SINA_FEATURES "sukisu susfs bbr ntfs3 wlblock tune tmpfs_xattr net cifs ntsync bbg bbrv3 perf opt o2 lz4 fq clang20 wq_power_efficient lazy_rcu erofs_lz4_neon crypto_ce_neon droidspaces nomount"

static ssize_t version_show(struct kobject *k, struct kobj_attribute *a, char *buf)
{
	return sysfs_emit(buf, "%s\n", "Sina Kernel v1.1");
}

static ssize_t features_show(struct kobject *k, struct kobj_attribute *a, char *buf)
{
	return sysfs_emit(buf, "%s\n", SINA_FEATURES);
}

static struct kobj_attribute sina_version_attr = __ATTR_RO(version);
static struct kobj_attribute sina_features_attr = __ATTR_RO(features);

static struct attribute *sina_attrs[] = {
	&sina_version_attr.attr,
	&sina_features_attr.attr,
	NULL,
};

static const struct attribute_group sina_group = {
	.attrs = sina_attrs,
};

static int __init sina_init(void)
{
	struct kobject *kobj;
	int ret;

	kobj = kobject_create_and_add("sina", kernel_kobj);
	if (!kobj)
		return -ENOMEM;
	ret = sysfs_create_group(kobj, &sina_group);
	if (ret)
		kobject_put(kobj);
	return ret;
}
late_initcall(sina_init);

/* SPDX-License-Identifier: GPL-2.0 */
#ifndef _LINUX_BBG_UNTRUSTED_H
#define _LINUX_BBG_UNTRUSTED_H

struct cred;

#ifdef CONFIG_BBG
void bbg_mark_cred_untrusted(struct cred *cred);
#else
static inline void bbg_mark_cred_untrusted(struct cred *cred)
{
}
#endif

#endif /* _LINUX_BBG_UNTRUSTED_H */

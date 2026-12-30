/*-
 * SPDX-License-Identifier: BSD-2-Clause
 *
 * mac_cloisonpf : le pf d'une jail est piloté par l'hôte seul. Dans une jail, le
 * privilège PRIV_NETINET_PF demande l'identité d'audit CLOISONPF_AUID, que l'hôte pose
 * (setauid(2)) avant jail_attach(2). Elle suit fork et execve ; une jail ne peut pas la
 * changer sans allow.setaudit.
 *
 * Refuse seulement, n'accorde rien. L'identité est une constante : ni sysctl, ni
 * variable du chargeur. Les ioctl de /dev/pf ne passent pas par ici : la jail ne doit
 * pas avoir ce nœud.
 */
#include <sys/param.h>
#include <sys/systm.h>
#include <sys/jail.h>
#include <sys/kernel.h>
#include <sys/module.h>
#include <sys/priv.h>
#include <sys/ucred.h>

#include <security/mac/mac_policy.h>

/* La même dans cloison-enclave (pfcheck.go) et cloison-pfd (pfd_jail.c). */
#define CLOISONPF_AUID	64001

static int
cloisonpf_priv_check(struct ucred *cred, int priv)
{

	if (priv == PRIV_NETINET_PF && jailed(cred) &&
	    cred->cr_audit.ai_auid != CLOISONPF_AUID)
		return (EPERM);
	return (0);
}

static struct mac_policy_ops cloisonpf_ops = {
	.mpo_priv_check = cloisonpf_priv_check,
};

/* Sans MPC_LOADTIME_FLAG_UNLOADOK : ne se décharge pas. */
MAC_POLICY_SET(&cloisonpf_ops, mac_cloisonpf, "CloisonOS pf in jails", 0, NULL);

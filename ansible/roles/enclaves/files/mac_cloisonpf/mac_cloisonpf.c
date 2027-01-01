/*-
 * SPDX-License-Identifier: BSD-2-Clause
 *
 * mac_cloisonpf : le réseau d'une jail est piloté par l'hôte seul. Dans une jail, pf, les
 * interfaces, les adresses, les routes, les voisins et les sysctl demandent l'identité
 * d'audit CLOISONPF_AUID, que l'hôte pose (setauid(2)) avant jail_attach(2). Elle suit fork
 * et execve ; une jail ne peut pas la changer sans allow.setaudit.
 *
 * net.inet.ipsec.filtertunnel et net.inet6.ipsec6.filtertunnel valent 1 dans chaque pile
 * réseau, sans exception : pf voit toujours ce qu'IPsec a déchiffré.
 *
 * La mémoire réservée (swapuse, rctl(8)) n'est comptée que par jail, par utilisateur et par
 * classe, qui suivent les réservations et les libérations. La part du processus est remise à
 * zéro à sa fin et à son entrée dans une jail.
 *
 * Refuse seulement, n'accorde rien. L'identité est une constante : ni sysctl, ni
 * variable du chargeur. Les ioctl de /dev/pf ne passent pas par ici : la jail ne doit
 * pas avoir ce nœud.
 */
/* Option de GENERIC, absente d'une compilation hors de l'arbre du noyau. */
#define RACCT

#include <sys/param.h>
#include <sys/systm.h>
#include <sys/eventhandler.h>
#include <sys/jail.h>
#include <sys/kernel.h>
#include <sys/lock.h>
#include <sys/module.h>
#include <sys/mutex.h>
#include <sys/osd.h>
#include <sys/priv.h>
#include <sys/proc.h>
#include <sys/racct.h>
#include <sys/sysctl.h>
#include <sys/ucred.h>

#include <net/vnet.h>
#include <netinet/in.h>
#include <security/mac/mac_policy.h>

/* La même dans cloison-enclave (pfcheck.go) et cloison-pfd (pfd_jail.c). */
#define CLOISONPF_AUID	64001

static int
cloisonpf_priv_check(struct ucred *cred, int priv)
{

	if (!jailed(cred) || cred->cr_audit.ai_auid == CLOISONPF_AUID)
		return (0);
	switch (priv) {
	case PRIV_NET_RAW:		/* sockets PF_KEY : IKE dans une jail */
		return (0);
	case PRIV_SYSCTL_WRITEJAIL:
	case PRIV_NETINET_PF:
	case PRIV_NETINET_CARP:
	case PRIV_NETINET_RAW:		/* sockets brutes, ICMPv6 compris */
	case PRIV_NETINET_ADDRCTRL6:
	case PRIV_NETINET_ND6:
	case PRIV_NETINET_SCOPE6:
	case PRIV_NETINET_ALIFETIME6:
		return (EPERM);
	}
	/* Tout le reste de la plage PRIV_NET_* : interfaces, adresses, routes. */
	return (priv >= PRIV_NET_BRIDGE && priv <= PRIV_NET_WG ? EPERM : 0);
}

SYSCTL_DECL(_net_inet_ipsec);
SYSCTL_DECL(_net_inet6_ipsec6);

static struct sysctl_oid *ft4, *ft6;

static struct sysctl_oid *
filtertunnel(struct sysctl_oid_list *l)
{
	struct sysctl_oid *o;

	RB_FOREACH(o, sysctl_oid_list, l)
		if (strcmp(o->oid_name, "filtertunnel") == 0)
			return (o);
	return (NULL);
}

/* Avant la première pile. Absents, cloison-enclave ne crée aucune Enclave. */
static void
filtertunnel_find(const void *arg __unused)
{

	sysctl_wlock();
	ft4 = filtertunnel(SYSCTL_CHILDREN(&sysctl___net_inet_ipsec));
	ft6 = filtertunnel(SYSCTL_CHILDREN(&sysctl___net_inet6_ipsec6));
	sysctl_wunlock();
}
SYSINIT(filtertunnel_find, SI_SUB_PROTO_FIREWALL, SI_ORDER_FIRST,
    filtertunnel_find, NULL);

static void
filtertunnel_set(const void *arg __unused)
{

	if (ft4 != NULL)
		*(int *)(curvnet->vnet_data_base + (uintptr_t)ft4->oid_arg1) = 1;
	if (ft6 != NULL)
		*(int *)(curvnet->vnet_data_base + (uintptr_t)ft6->oid_arg1) = 1;
}
VNET_SYSINIT(filtertunnel_set, SI_SUB_PROTO_FIREWALL, SI_ORDER_SECOND,
    filtertunnel_set, NULL);

/* Hôte compris. La valeur demandée n'est pas lue : elle est encore en espace utilisateur. */
static int
cloisonpf_check_sysctl(struct ucred *cred __unused, struct sysctl_oid *oidp,
    void *arg1 __unused, int arg2 __unused, struct sysctl_req *req)
{

	return (req->newptr != NULL && (oidp == ft4 || oidp == ft6) ? EPERM : 0);
}

/* Sans kern.racct.enable, p_racct est nul. */
static void
swapuse_reset(void *arg __unused, struct proc *p)
{

	if (!racct_enable)
		return;
	RACCT_LOCK();
	p->p_racct->r_resources[RACCT_SWAP] = 0;
	RACCT_UNLOCK();
}
EVENTHANDLER_DEFINE(process_exit, swapuse_reset, NULL, EVENTHANDLER_PRI_ANY);

/* Appelée avant que le noyau ne transfère le compte du processus à la jail. */
static int
swapuse_attach(void *obj __unused, void *td)
{

	swapuse_reset(NULL, ((struct thread *)td)->td_proc);
	return (0);
}

static void
swapuse_init(const void *arg __unused)
{
	static const osd_method_t methods[PR_MAXMETHOD] = {
		[PR_METHOD_ATTACH] = swapuse_attach,
	};

	osd_jail_register(NULL, methods);
}
SYSINIT(swapuse_init, SI_SUB_DRIVERS, SI_ORDER_ANY, swapuse_init, NULL);

static struct mac_policy_ops cloisonpf_ops = {
	.mpo_priv_check = cloisonpf_priv_check,
	.mpo_system_check_sysctl = cloisonpf_check_sysctl,
};

/* Sans MPC_LOADTIME_FLAG_UNLOADOK : ne se décharge pas. */
MAC_POLICY_SET(&cloisonpf_ops, mac_cloisonpf, "CloisonOS network in jails", 0, NULL);
MODULE_DEPEND(mac_cloisonpf, ipsec, 1, 1, 1);

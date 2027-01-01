/*-
 * SPDX-License-Identifier: BSD-2-Clause
 *
 * Contrôle d'un paquet déchiffré contre la politique de sa SA (RFC 4301, 5.2, étape 4) : en
 * mode tunnel, il doit être couvert par une politique d'entrée qui porte le reqid de la SA
 * qui l'a apporté. Sinon, il est jeté et compté.
 *
 * Exception : une interface ipsec(4) n'a pas de politique dans la SPD. Ses SA portent un reqid
 * de la plage SITE_REQID, que seul ce qui pilote IPsec attribue ; leurs paquets passent sans
 * politique, mais jamais avec une adresse qu'une politique donne à une autre SA.
 *
 * Le paquet déchiffré ne garde rien des calculs de somme confiés à l'interface d'émission pour le
 * paquet extérieur, dans tous les modes.
 *
 * N'accorde rien. Même point d'accroche qu'enc(4), sans interface ; appelé par pile réseau,
 * sous l'epoch du réseau et une référence sur la SA.
 */
#include <sys/param.h>
#include <sys/systm.h>
#include <sys/hhook.h>
#include <sys/kernel.h>
#include <sys/khelp.h>
#include <sys/mbuf.h>
#include <sys/socket.h>
#include <sys/sysctl.h>

#include <net/if.h>
#include <net/if_var.h>
#include <net/if_enc.h>
#include <net/vnet.h>
#include <netinet/in.h>
#include <netinet/ip.h>
#include <netinet/ip6.h>
#include <netipsec/ipsec.h>
#include <netipsec/key.h>
#include <netipsec/keydb.h>

/* Haut de la plage manuelle du noyau (IPSEC_MANUAL_REQID_MAX, 0x3fff). */
#define SITE_REQID_MIN	0x2000
#define SITE_REQID_MAX	0x3fff

/* Calculs confiés à l'interface d'émission (CSUM_SND_TAG : référence, pas un calcul). */
#define CSUM_TX		(CSUM_FLAGS_TX & ~CSUM_SND_TAG)

VNET_DEFINE_STATIC(int, spcheck_dropped);
SYSCTL_DECL(_net_inet_ipsec);
SYSCTL_INT(_net_inet_ipsec, OID_AUTO, cloison_spcheck_dropped,
    CTLFLAG_VNET | CTLFLAG_RD, &VNET_NAME(spcheck_dropped), 0,
    "Decrypted packets outside the policy of their SA");

static bool
covered(const struct secasindex *sa, int af, const struct mbuf *m)
{
	struct secpolicyindex idx;
	struct secpolicy *sp;
	struct ip ip;
	struct ip6_hdr ip6;
	bool ok;

	bzero(&idx, sizeof(idx));
	idx.dir = IPSEC_DIR_INBOUND;
	idx.ul_proto = IPSEC_ULPROTO_ANY;
	idx.src.sa.sa_family = idx.dst.sa.sa_family = af;
	/* m_copydata : l'en-tête peut être réparti sur plusieurs mbuf. */
	if (af == AF_INET && m->m_pkthdr.len >= (int)sizeof(ip)) {
		m_copydata(m, 0, sizeof(ip), (caddr_t)&ip);
		idx.src.sin.sin_len = idx.dst.sin.sin_len = sizeof(idx.src.sin);
		idx.src.sin.sin_addr = ip.ip_src;
		idx.dst.sin.sin_addr = ip.ip_dst;
		idx.prefs = idx.prefd = 8 * sizeof(ip.ip_src);
	} else if (af == AF_INET6 && m->m_pkthdr.len >= (int)sizeof(ip6)) {
		m_copydata(m, 0, sizeof(ip6), (caddr_t)&ip6);
		/* Encore adressé à la SA : ce n'est pas un paquet intérieur. */
		if (sa->dst.sa.sa_family == AF_INET6 &&
		    IN6_ARE_ADDR_EQUAL(&ip6.ip6_dst, &sa->dst.sin6.sin6_addr))
			return (false);
		idx.src.sin6.sin6_len = idx.dst.sin6.sin6_len = sizeof(idx.src.sin6);
		idx.src.sin6.sin6_addr = ip6.ip6_src;
		idx.dst.sin6.sin6_addr = ip6.ip6_dst;
		idx.prefs = idx.prefd = 8 * sizeof(ip6.ip6_src);
	} else
		return (false);

	sp = key_allocsp(&idx, IPSEC_DIR_INBOUND);
	if (sp == NULL)
		return (sa->reqid >= SITE_REQID_MIN && sa->reqid <= SITE_REQID_MAX);
	ok = sp->policy == IPSEC_POLICY_IPSEC && sp->tcount > 0 &&
	    sa->reqid != 0 && sp->req[sp->tcount - 1]->saidx.reqid == sa->reqid;
	key_freesp(&sp);
	return (ok);
}

static int
spcheck(int32_t type __unused, int32_t id __unused, void *udata __unused,
    void *ctx_data, void *hdata __unused, struct osd *hosd __unused)
{
	struct ipsec_ctx_data *ctx = ctx_data;
	const struct secasindex *sa = &ctx->sav->sah->saidx;

	if (ctx->enc != IPSEC_ENC_AFTER || *ctx->mp == NULL)
		return (0);
	(*ctx->mp)->m_pkthdr.csum_flags &= ~CSUM_TX;
	if (sa->mode == IPSEC_MODE_TRANSPORT || covered(sa, ctx->af, *ctx->mp))
		return (0);
	atomic_add_int(&VNET(spcheck_dropped), 1);
	/* L'appelant ne lit pas le code de retour : un mbuf absent est un paquet jeté. */
	m_freem(*ctx->mp);
	*ctx->mp = NULL;
	return (EACCES);
}

/* Une seule fonction pour les deux familles ; add faux : la retirer. */
static void
spcheck_hooks(bool add)
{
	const struct hookinfo h = { .hook_func = spcheck, .hook_type = HHOOK_TYPE_IPSEC_IN };
	int error __diagused, i;

	for (i = 0; i < HHOOK_IPSEC_COUNT; i++) {
		error = add ? hhook_add_hook(V_ipsec_hhh_in[i], &h, HHOOK_WAITOK) :
		    hhook_remove_hook(V_ipsec_hhh_in[i], &h);
		KASSERT(error == 0, ("%s: %d", __func__, error));
	}
}

static void
spcheck_init(const void *arg __unused)
{

	spcheck_hooks(true);
}
VNET_SYSINIT(spcheck_init, SI_SUB_PROTO_IFATTACHDOMAIN, SI_ORDER_ANY,
    spcheck_init, NULL);

/* Avant la destruction des points d'accroche, comme enc(4). */
static void
spcheck_uninit(const void *arg __unused)
{

	spcheck_hooks(false);
}
VNET_SYSUNINIT(spcheck_uninit, SI_SUB_PROTO_DOMAIN, SI_ORDER_FOURTH,
    spcheck_uninit, NULL);

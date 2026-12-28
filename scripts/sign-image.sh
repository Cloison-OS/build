#!/bin/sh
# SPDX-License-Identifier: BSD-2-Clause
#
# Signature hors ligne d'une image CloisonOS exportée, par le porteur, avec une YubiKey (ADR-0042).
#
#   sign-image.sh sign <répertoire> <certificat.crt> <clé>
#       Signe SHA256SUMS (CMS détaché, ECDSA P-384, SHA-384), puis vérifie la signature.
#       <clé> : URI pkcs11: de la YubiKey, ou fichier de clé (essais). Le répertoire peut ne
#       contenir que SHA256SUMS : c'est le cas sur la machine hors réseau.
#   sign-image.sh verify <répertoire>
#       Vérifie tout : images et manifeste contre SHA256SUMS, signature, empreinte du certificat.
#       À lancer sur le poste avant de transporter SHA256SUMS (la signature manque alors, et le
#       script le dit), puis au retour de la signature.
#
# Le certificat doit avoir une empreinte publiée dans le README ; il peut y en avoir plusieurs.
# YubiKey : PKCS11_PROVIDER_MODULE désigne le module PKCS#11 (libykcs11.so), et le fournisseur
# pkcs11 d'OpenSSL 3 doit être installé. Le code PIN est demandé, jamais passé en argument.
# Rien n'est mis en ligne : la publication se fait après validation du porteur.
set -eu
LC_ALL=C
export LC_ALL

usage() {
	echo "usage : sh scripts/sign-image.sh sign <répertoire> <certificat.crt> <clé | pkcs11:…>" >&2
	echo "        sh scripts/sign-image.sh verify <répertoire>" >&2
	exit 2
}
fail() { echo "ÉCHEC : $*" >&2; exit 1; }

README=$(cd "$(dirname "$0")/.." && pwd)/README.md
# shellcheck disable=SC2016  # accents graves littéraux, ceux du README
PINNED=$(sed -n 's/^- Empreinte du certificat de signature des images (.*) : `\([0-9a-f]\{64\}\)`$/\1/p' "$README")

fingerprint() { openssl x509 "$@" -outform DER | sha256sum | cut -c1-64; }

# pinned <empreinte> : publiée dans le README ?
pinned() {
	[ -n "$PINNED" ] || fail "aucune empreinte de certificat publiée dans le README"
	printf '%s\n' "$PINNED" | grep -qx "$1" || fail "certificat $1 absent des empreintes publiées"
}

# signature <fichier.p7s> : signature de SHA256SUMS par un certificat publié, et un seul.
signature() {
	certs=$(openssl pkcs7 -inform DER -in "$1" -print_certs) || fail "$1 illisible"
	[ "$(printf '%s\n' "$certs" | grep -c 'BEGIN CERTIFICATE')" = 1 ] || fail "$1 : un seul certificat attendu"
	fp=$(printf '%s\n' "$certs" | fingerprint)
	pinned "$fp"
	# -noverify : certificat auto-signé, c'est l'empreinte vérifiée ci-dessus qui fait foi.
	openssl cms -verify -binary -inform DER -in "$1" -content SHA256SUMS -noverify -out /dev/null 2>/dev/null ||
		fail "signature de SHA256SUMS invalide"
	echo "   signature valide, certificat $fp"
}

[ $# -ge 2 ] || usage
CMD=$1 DIR=$2
[ -f "$DIR/SHA256SUMS" ] || fail "$DIR/SHA256SUMS absent"

case "$CMD" in
verify)
	[ $# -eq 2 ] || usage
	cd "$DIR"
	echo "== Empreintes"
	sha256sum --strict -c SHA256SUMS || fail "un fichier ne correspond pas à SHA256SUMS"
	n=0
	for f in *.qcow2 *.vhdx *-MANIFEST.txt; do
		[ -e "$f" ] || continue
		n=$((n + 1))
		awk -v f="$f" '{ sub(/^\*/, "", $2) } $2 == f { ok = 1 } END { exit !ok }' SHA256SUMS ||
			fail "$f absent de SHA256SUMS"
	done
	[ "$n" -gt 0 ] || fail "aucune image dans $DIR"
	echo "   empreinte de SHA256SUMS : $(sha256sum SHA256SUMS | cut -c1-64)"
	echo "== Signature"
	[ -f SHA256SUMS.p7s ] || { echo "   ABSENTE : image non signée"; exit 3; }
	signature SHA256SUMS.p7s
	;;
sign)
	[ $# -eq 4 ] || usage
	CRT=$3 KEY=$4
	[ -f "$CRT" ] || fail "certificat absent"
	# Chemins absolus : le script travaille ensuite dans le répertoire de l'image.
	CRT=$(cd "$(dirname "$CRT")" && pwd)/$(basename "$CRT")
	case "$KEY" in
	pkcs11:*)
		case "$KEY" in *pin-value=*) fail "code PIN dans l'URI : il est demandé à la saisie" ;; esac
		[ -n "${PKCS11_PROVIDER_MODULE:-}" ] || fail "PKCS11_PROVIDER_MODULE non défini"
		;;
	*)
		[ -f "$KEY" ] || fail "clé absente"
		KEY=$(cd "$(dirname "$KEY")" && pwd)/$(basename "$KEY")
		;;
	esac
	[ ! -e "$DIR/SHA256SUMS.p7s" ] || fail "$DIR/SHA256SUMS.p7s existe déjà"
	pinned "$(fingerprint -in "$CRT")"

	umask 077
	cd "$DIR"
	trap 'rm -f SHA256SUMS.p7s.tmp' EXIT
	trap 'exit 1' INT TERM
	echo "== À signer (empreinte de SHA256SUMS, à comparer à celle du poste) :"
	echo "   $(sha256sum SHA256SUMS | cut -c1-64)"
	sed 's/^/   /' SHA256SUMS
	echo "== Signature (code PIN, puis contact sur la YubiKey)"
	set -- -sign -binary -in SHA256SUMS -signer "$CRT" -inkey "$KEY" -md sha384 -outform DER -out SHA256SUMS.p7s.tmp
	case "$KEY" in pkcs11:*) set -- "$@" -provider default -provider pkcs11 ;; esac
	openssl cms "$@" || fail "signature refusée"
	signature SHA256SUMS.p7s.tmp
	chmod 644 SHA256SUMS.p7s.tmp
	mv SHA256SUMS.p7s.tmp SHA256SUMS.p7s
	echo "== $DIR/SHA256SUMS.p7s créé. Rien n'est publié."
	;;
*) usage ;;
esac

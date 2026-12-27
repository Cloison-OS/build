#!/bin/sh
# SPDX-License-Identifier: BSD-2-Clause
#
# Signature hors ligne d'une image CloisonOS exportée (build#26), par le porteur, avec sa clé.
# Même procédure que les versions du client Windows (client-windows, scripts/sign-release.sh) :
# 1. vérifie que le certificat est celui dont l'empreinte est épinglée dans le README ;
# 2. vérifie SHA256SUMS contre les fichiers du répertoire, et qu'aucune image n'y manque ;
# 3. signe SHA256SUMS (CMS détaché, ECDSA P-384, SHA-384), puis vérifie la signature et
#    l'empreinte du certificat qu'elle contient.
# Rien n'est mis en ligne : la publication se fait après validation du porteur.
#
# Usage : sh scripts/sign-image.sh <répertoire de l'image> <certificat.crt> <clé.key>
# Phrase de passe : demandée, ou lue selon SIGN_PASSIN (syntaxe -passin d'OpenSSL, ex. fd:3),
# pour la passer depuis le gestionnaire de mots de passe sans l'écrire sur disque.
set -eu

[ $# -eq 3 ] || { echo "usage : sh scripts/sign-image.sh <répertoire> <certificat.crt> <clé.key>"; exit 2; }
DIR=$1 CRT=$2 KEY=$3
README=$(cd "$(dirname "$0")/.." && pwd)/README.md
if [ ! -f "$CRT" ] || [ ! -f "$KEY" ]; then echo "ÉCHEC : certificat ou clé absent"; exit 1; fi
# Chemins absolus : le script travaille ensuite dans le répertoire de l'image.
CRT=$(cd "$(dirname "$CRT")" && pwd)/$(basename "$CRT")
KEY=$(cd "$(dirname "$KEY")" && pwd)/$(basename "$KEY")
[ -f "$DIR/SHA256SUMS" ] || { echo "ÉCHEC : $DIR/SHA256SUMS absent"; exit 1; }
[ ! -e "$DIR/SHA256SUMS.p7s" ] || { echo "ÉCHEC : $DIR/SHA256SUMS.p7s existe déjà"; exit 1; }

FP=$(openssl x509 -in "$CRT" -outform DER | sha256sum | cut -c1-64)
# shellcheck disable=SC2016  # accents graves littéraux, ceux du README
PINNED=$(sed -n 's/^.*Empreinte du certificat de signature des versions : `\([0-9a-f]\{64\}\)`.*$/\1/p' "$README")
[ -n "$PINNED" ] || { echo "ÉCHEC : empreinte épinglée absente du README"; exit 1; }
[ "$FP" = "$PINNED" ] || { echo "ÉCHEC : certificat $FP différent de l'empreinte publiée $PINNED"; exit 1; }

umask 077
cd "$DIR"
trap 'rm -f SHA256SUMS.p7s.tmp' EXIT INT TERM

echo "== Empreintes"
sha256sum -c SHA256SUMS
for f in *.qcow2 *.vhdx *-MANIFEST.txt; do
	[ -e "$f" ] || continue
	awk -v f="$f" '{ sub(/^\*/, "", $2) } $2 == f { ok = 1 } END { exit !ok }' SHA256SUMS ||
		{ echo "ÉCHEC : $f absent de SHA256SUMS"; exit 1; }
done

echo "== Signature"
openssl cms -sign -binary -in SHA256SUMS -signer "$CRT" -inkey "$KEY" -md sha384 \
	${SIGN_PASSIN:+-passin "$SIGN_PASSIN"} -outform DER -out SHA256SUMS.p7s.tmp
openssl cms -verify -binary -inform DER -in SHA256SUMS.p7s.tmp -content SHA256SUMS \
	-certfile "$CRT" -CAfile "$CRT" -purpose any -out /dev/null
# Certificat contenu dans la signature : c'est lui que l'utilisateur compare à l'empreinte.
SFP=$(openssl pkcs7 -inform DER -in SHA256SUMS.p7s.tmp -print_certs | openssl x509 -outform DER | sha256sum | cut -c1-64)
[ "$SFP" = "$PINNED" ] || { echo "ÉCHEC : certificat de la signature $SFP"; exit 1; }
chmod 644 SHA256SUMS.p7s.tmp
mv SHA256SUMS.p7s.tmp SHA256SUMS.p7s
echo "   signature vérifiée, certificat $FP"
echo "== $DIR/SHA256SUMS.p7s créé. Rien n'est publié."

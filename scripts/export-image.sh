#!/bin/sh
# SPDX-License-Identifier: BSD-2-Clause
#
# Export de l'image CloisonOS Flex construite sur le banc (build#26), VM arrêtée :
# 1. qcow2 compressé et aplati (aucune image de base), contrôlé par qemu-img check et info ;
# 2. en option, conversion vhdx pour Hyper-V (disque dynamique) ;
# 3. manifeste : provenance fournie par le banc (--info : commits des dépôts, binaires),
#    image de base FreeBSD (nom, empreinte SHA-256), fichiers produits ;
# 4. SHA256SUMS des fichiers produits.
# Rien n'est signé ni publié ici : la signature est faite hors ligne par le porteur
# (scripts/sign-image.sh), la publication seulement après sa validation.
#
# Usage : sh scripts/export-image.sh [--vhdx] [--info <fichier>] [--base <image>] <disque.qcow2> <sortie> <nom>
#   <disque.qcow2>  disque de l'image, VM arrêtée : disque de l'image recopié par finalize
#                   (vms/<vm>/image.qcow2, build#34), ou overlay du banc (vms/<vm>/disk.qcow2)
#   --base <image>  image FreeBSD de base pour le manifeste, quand le disque n'en a pas
#                   (disque de l'image) ; défaut : la dernière image de la chaîne du disque
#   <sortie>        répertoire de sortie (non versionné), créé au besoin
#   <nom>           préfixe des fichiers, ex. CloisonOS-Flex-0.0.1-amd64
# Lancé par bin/build-image du banc (lab#9). Outils : qemu-img, sha256sum.
set -eu

VHDX=0 INFO='' BASE=''
while [ $# -gt 0 ]; do
	case "$1" in
	--vhdx) VHDX=1; shift ;;
	--base) [ $# -ge 2 ] || { echo "ÉCHEC : --base sans fichier"; exit 2; }; BASE=$2; shift 2 ;;
	--info) [ $# -ge 2 ] || { echo "ÉCHEC : --info sans fichier"; exit 2; }; INFO=$2; shift 2 ;;
	--) shift; break ;;
	-*) echo "ÉCHEC : option inconnue $1"; exit 2 ;;
	*) break ;;
	esac
done
[ $# -eq 3 ] || { echo "usage : sh scripts/export-image.sh [--vhdx] [--info <fichier>] [--base <image>] <disque.qcow2> <sortie> <nom>"; exit 2; }
DISK=$1 OUT=$2 NAME=$3
echo "$NAME" | grep -Eq '^[0-9A-Za-z][0-9A-Za-z.+-]*$' || { echo "ÉCHEC : nom $NAME"; exit 1; }
[ -f "$DISK" ] || { echo "ÉCHEC : disque absent : $DISK"; exit 1; }
[ -z "$INFO" ] || [ -f "$INFO" ] || { echo "ÉCHEC : fichier de provenance absent : $INFO"; exit 1; }
[ -z "$BASE" ] || [ -f "$BASE" ] || { echo "ÉCHEC : image de base absente : $BASE"; exit 1; }
command -v qemu-img >/dev/null || { echo "ÉCHEC : qemu-img absent"; exit 1; }

QCOW=$NAME.qcow2 VHD=$NAME.vhdx MANIFEST=$NAME-MANIFEST.txt
mkdir -p "$OUT"
for f in "$QCOW" "$VHD" "$MANIFEST" SHA256SUMS SHA256SUMS.p7s; do
	[ ! -e "$OUT/$f" ] || { echo "ÉCHEC : $OUT/$f existe déjà"; exit 1; }
done

# Le verrou de qemu-img refuse un disque ouvert en écriture : la VM doit être arrêtée.
qemu-img info "$DISK" >/dev/null || { echo "ÉCHEC : disque illisible ou VM en marche : $DISK"; exit 1; }
if [ -z "$BASE" ]; then
	BASE=$(qemu-img info --output=json --backing-chain "$DISK" |
		sed -n 's/^ *"filename": "\(.*\)",\{0,1\}$/\1/p' | tail -n 1)
	[ -n "$BASE" ] || BASE=$DISK
fi

# Fichiers en cours d'écriture sous un nom temporaire : un fichier final est toujours complet.
umask 022
TMP=$OUT/.export-$$
trap 'rm -f "$TMP".*' EXIT INT TERM

echo "== qcow2 compressé, aplati ($QCOW)"
qemu-img convert -O qcow2 -c "$DISK" "$TMP.qcow2"
qemu-img check -q "$TMP.qcow2"
if qemu-img info --output=json "$TMP.qcow2" | grep -q '"backing-filename"'; then
	echo "ÉCHEC : le qcow2 exporté a encore une image de base"; exit 1
fi
mv "$TMP.qcow2" "$OUT/$QCOW"
qemu-img info "$OUT/$QCOW" | sed 's/^/   /'

if [ "$VHDX" = 1 ]; then
	echo "== vhdx pour Hyper-V, dynamique ($VHD)"
	qemu-img convert -O vhdx -o subformat=dynamic "$OUT/$QCOW" "$TMP.vhdx"
	qemu-img check -q "$TMP.vhdx"
	mv "$TMP.vhdx" "$OUT/$VHD"
	qemu-img info "$OUT/$VHD" | sed 's/^/   /'
fi

echo "== Manifeste ($MANIFEST)"
{
	echo "# Manifeste de construction de $NAME (pré-version de banc, non publiée)"
	echo "nom = $NAME"
	echo "construit = $(date -u +%Y-%m-%dT%H:%M:%SZ)"
	echo "export = $(qemu-img --version | head -n 1)"
	[ -z "$INFO" ] || grep -v '^[[:space:]]*\(#\|$\)' "$INFO"
	echo "base.fichier = $(basename "$BASE")"
	echo "base.sha256 = $(sha256sum "$BASE" | cut -c1-64)"
	# Taille du disque vu par la VM (première ligne : l'image, pas son fichier hôte).
	echo "image.taille_virtuelle = $(qemu-img info "$OUT/$QCOW" | sed -n 's/^virtual size: .*(\([0-9]*\) bytes)$/\1/p' | head -n 1) octets"
	for f in "$QCOW" "$VHD"; do
		[ -f "$OUT/$f" ] && echo "fichier.$f = $(stat -c %s "$OUT/$f") octets"
	done
	echo "# Empreintes : SHA256SUMS ; signature (porteur) : SHA256SUMS.p7s"
} > "$TMP.manifest"
mv "$TMP.manifest" "$OUT/$MANIFEST"
sed 's/^/   /' "$OUT/$MANIFEST"

echo "== SHA256SUMS"
(
	cd "$OUT"
	set -- "$QCOW"
	[ -f "$VHD" ] && set -- "$@" "$VHD"
	sha256sum -- "$@" "$MANIFEST" > SHA256SUMS.tmp
	mv SHA256SUMS.tmp SHA256SUMS
	sha256sum -c --quiet SHA256SUMS
	sed 's/^/   /' SHA256SUMS
)
echo "== Export terminé : $OUT (non signé ; signature : sh scripts/sign-image.sh $OUT <certificat.crt> <clé.key>)"

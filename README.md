# build

Construction de l'image CloisonOS : préparation par Ansible, contrôle « aucun interpréteur », export et signature.

- **Contenu** : `ansible/` (rôles et playbooks de l'image Flex, voir [ansible/README.md](ansible/README.md)), `scripts/` (export et signature).
- **Prévu** : poudriere, `src.conf` (`WITHOUT_*`), noyau, correctifs minimaux et flavor Locked, overlay des paquets `cloison-*`, SBOM.

## État

En développement : le dépôt construit une image Flex de banc, non publiée. Les décisions d'architecture sont consignées sous forme d'[ADR](https://github.com/Cloison-OS/docs/blob/main/docs/decisions/README.md).

## Licence

[BSD-2-Clause](LICENSE).

## Image Flex de banc (J0)

Pré-version de banc, **non publiée** : rien n'est mis en ligne avant validation du porteur.

1. **Construction** (lab#9), une seule commande depuis le banc : `bin/build-image [--vhdx]`. VM neuve `img0` depuis l'image FreeBSD officielle, `helpers.yml` sur `build0`, `flex.yml` avec l'inventaire `ansible/inventories/image` (SSH retiré par `finalize`, contrôles bloquants, racine généralisée recopiée sur le **disque de l'image**, disque neuf attaché à `img0` : nouvelle table GPT, nouveau pool, seuls les blocs vivants, voir `ansible/README.md`), arrêt ACPI, puis export de ce seul disque. Résultat et journal dans `exports/CloisonOS-Flex-<version>/` du banc (non versionné).
2. **Export** (`scripts/export-image.sh`, lancé par le banc) :

   | Fichier | Rôle |
   |---|---|
   | `CloisonOS-Flex-<version>-amd64.qcow2` | image compressée, aplatie (aucune image de base) |
   | `CloisonOS-Flex-<version>-amd64.vhdx` | en option (`--vhdx`) : Hyper-V, génération 2 (UEFI), disque dynamique |
   | `CloisonOS-Flex-<version>-amd64-MANIFEST.txt` | provenance : commits des dépôts `lab`, `build`, `cloisonos`, `helpers`, empreintes des binaires embarqués, image FreeBSD de base et son empreinte |
   | `SHA256SUMS`, `SHA256SUMS.p7s` | empreintes des images et du manifeste, et leur **signature** (CMS détaché, ECDSA P-384, SHA-384) |
   | `CloisonOS-Flex-<version>-amd64-build.log`, `-serial.log` | journal de construction et console de la VM, conservés avec l'image (hors `SHA256SUMS`) |

3. **Signature hors ligne** par le porteur, même procédure que les versions du client Windows : `sh scripts/sign-image.sh <répertoire> <certificat.crt> <clé.key>`. La phrase de passe est demandée, ou lue selon `SIGN_PASSIN` (syntaxe `-passin` d'OpenSSL, par exemple `fd:3`), pour ne jamais l'écrire sur disque. Le script vérifie le certificat contre l'empreinte épinglée ci-dessous, puis `SHA256SUMS`, signe, et vérifie la signature et le certificat qu'elle contient. La clé ne passe jamais par la CI ni par le banc.

Empreinte du certificat de signature des versions : `4ac7fc9e53d63ca974d947beb8974cf8f2c9c095b47dbda92881389b35cb75b6`

C'est le certificat des versions du client Windows (`signature/cloisonos-release-signing.crt` du dépôt `client-windows`) : ECDSA P-384, auto-signé, usage signature seulement.

**Vérifier une image** avant de l'utiliser (OpenSSL), dans le répertoire des fichiers :

```sh
openssl cms -verify -binary -inform DER -in SHA256SUMS.p7s -content SHA256SUMS -noverify -out /dev/null
openssl pkcs7 -inform DER -in SHA256SUMS.p7s -print_certs | openssl x509 -outform DER | sha256sum   # = empreinte ci-dessus
sha256sum -c --ignore-missing SHA256SUMS
```

`-noverify` ne vérifie pas la chaîne du certificat auto-signé : c'est la comparaison de son empreinte à celle publiée qui fait foi. Sous Windows, la vérification PowerShell du README du client Windows s'applique telle quelle.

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

3. **Signature hors ligne** par le porteur (`scripts/sign-image.sh`), avec l'une de deux YubiKey 5 au format NFC. Chacune a sa propre clé privée ECDSA P-384, générée dedans ([ADR-0042](https://github.com/Cloison-OS/docs/blob/main/docs/decisions/ADR-0042-release-signing.md)). La clé ne passe ni par la CI, ni par le banc.

**Aucune image n'est encore signée** : les deux certificats seront créés à la réception des YubiKey, et leurs empreintes publiées ici, une ligne chacune. D'ici là, le script refuse de signer comme de vérifier une signature.

### Signer une image
Trois étapes, pour que la YubiKey ne serve que sur une machine hors réseau :

1. **Poste habituel** : `sh scripts/sign-image.sh verify <répertoire>` compare les fichiers à `SHA256SUMS`, affiche l'empreinte de `SHA256SUMS` et signale que la signature manque (code 3).
2. **Machine hors réseau** : `SHA256SUMS` y est copié seul, avec ce dépôt et le certificat. Comparer l'empreinte affichée à celle de l'étape 1 avant de saisir le code PIN.

   ```sh
   export PKCS11_PROVIDER_MODULE=/usr/lib/x86_64-linux-gnu/libykcs11.so
   sh scripts/sign-image.sh sign <répertoire> <certificat.crt> 'pkcs11:id=%02;type=private'
   ```

   Paquets nécessaires sous Debian ou Ubuntu : `openssl` (3.x), `pkcs11-provider`, `ykcs11`. `%02` désigne l'emplacement PIV 9c.
3. **Poste habituel** : recopier `SHA256SUMS.p7s` à côté de l'image, puis relancer `verify`.

**Vérifier une image** avant de l'utiliser (OpenSSL), dans le répertoire des fichiers :

```sh
openssl cms -verify -binary -inform DER -in SHA256SUMS.p7s -content SHA256SUMS -noverify -out /dev/null
openssl pkcs7 -inform DER -in SHA256SUMS.p7s -print_certs | openssl x509 -outform DER | sha256sum   # = l'une des empreintes publiées
sha256sum -c --ignore-missing SHA256SUMS
```

`-noverify` ne vérifie pas la chaîne du certificat auto-signé : c'est la comparaison de son empreinte à celle publiée qui fait foi. Sous Windows, la vérification PowerShell du README du client Windows s'applique telle quelle.

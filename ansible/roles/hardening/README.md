# Rôle `hardening` : BP-028 adapté à FreeBSD (CloisonOS Flex)

Durcissement **par configuration** de l'image Flex, d'après le guide ANSSI
« Recommandations de configuration d'un système GNU/Linux » (ANSSI-BP-028 v2.0, 03/10/2022),
transposé à FreeBSD 15.2. Les durcissements compilés relèvent de Locked (ADR-0010) :
Flex n'est jamais présentée comme conforme BP-028 niveau E.

Chaque tâche porte l'étiquette de sa règle : `ansible-playbook playbooks/flex.yml --tags bp028_r58`.
Les contrôles finaux (`--tags bp028_verify`) échouent si l'état attendu n'est pas atteint.

## Matrice

Statut : **A** appliqué par le rôle, **P** partiel, **C** prévu ailleurs (cible indiquée),
**N** non applicable à FreeBSD ou au produit.

| Règle | Niv. | Statut | FreeBSD / CloisonOS |
|---|---|---|---|
| R1 Matériel | R | C | Hors image (choix d'hébergement, ADR-0021) |
| R2 BIOS/UEFI | I | C | Hors image |
| R3 Démarrage sécurisé UEFI | I | C | `loader.efi` signé : à étudier (Locked) |
| R4 Remplacer les clés préchargées | E | C | Locked |
| R5 Mot de passe du chargeur | I | P | `password=` dans `loader.conf` si `cloison_hardening_loader_password` ; valeur générée par `cloison-secretd` (ADR-0026) |
| R6 Protéger la ligne de commande noyau | E | P | `/boot` 0700, `loader.conf` 0600 ; R5 ; intégrité : Locked |
| R7 IOMMU | R | C | `hw.dmar.enable` / `hw.amdiommu` : à valider sur matériel réel |
| R8 Options mémoire | I | A | ASLR et PIE actifs par défaut ; `kern.elf64.allow_wx=0` (W^X) |
| R9 Options noyau | I | A | `security.bsd.*` (visibilité des processus, msgbuf, kenv, mlock), `kern.randompid`, ressources réseau bornées par service, pas de vidage mémoire ; aucun vidage noyau sur disque (`dumpdev=NO`, aucun `dumpdev` dans `loader.conf`, `dumpon -l` = `/dev/null`, contrôle bloquant) |
| R10 Interdire le chargement de modules | R | A | `kern_securelevel=1` en fin de démarrage (2+ en Locked) |
| R11 Yama (ptrace) | I | A | `security.bsd.unprivileged_proc_debug=0` |
| R12 Réseau IPv4 | I | A | Aussi posé dans chaque jail par `cloison-enclave` (non hérité). Pas de redirections ni de routage par la source, `blackhole`, `random_id`, `drop_synfin`. En IPv4 et en IPv6, sommes de contrôle calculées à la réception sur les interfaces virtio (`hw.vtnet.fixup_needs_csum=1` dans `loader.conf`, contrôle bloquant de `finalize`) |
| R13 IPv6 | I | P | Conservé (routeur IPv6) mais durci : `ip6.redirect=0`, `icmp6.rediraccept=0` |
| R14 Systèmes de fichiers | I | A | `hardlink_check_uid/gid=1` |
| R15–R27 Options de compilation noyau | R/E | C | Équivalents FreeBSD (`src.conf`, noyau) : Locked, patchset (ADR-0011) |
| R28 Partitionnement | I | A | ZFS : `exec=off` et `setuid=off` sur `/tmp`, `/var/tmp`, `/var/mail` ; `setuid=off`, `devices=off` sur `/home` ; `/var/log`, `/var/audit` déjà `exec=off` |
| R29 Restreindre `/boot` | R | A | `/boot` 0700 |
| R30 Comptes inutilisés | M | A | `root` (sans mot de passe dans l'image cloud) et `toor` verrouillés ; `toor` sans shell |
| R31 Mots de passe robustes | M | A | `pam_passwdqc` (phrase de passe, 15 caractères minimum) ; `nullok` retiré |
| R32 Expirer les sessions | I | P | SSH : `ChannelTimeout`, `UnusedConnectionTimeout`, `ClientAlive*` ; console : à traiter (`sh` n'a pas `TMOUT`) |
| R33 Imputabilité de l'administration | I | A | Aucune connexion root directe (`ttys` `insecure`, `PermitRootLogin no`) ; élévation par `doas` journalisée |
| R34 Désactiver les comptes de service | I | A | Comptes système sans shell ni mot de passe (base FreeBSD) |
| R35 Comptes de service uniques | I | C | Un utilisateur par démon CloisonOS (`cloison-secretd`...) |
| R36 umask | R | A | `umask=027` (classe `default` de `login.conf`) |
| R37 Contrôle d'accès obligatoire | R | C | `mac_bsdextended` pour `cloison-secretd` (ADR-0015) |
| R38–R44 sudo | R | C | `doas` à la place de sudo ; règles limitées et journalisées en Flex (ADR-0016), aucun en Locked. Banc : `permit nopass :wheel` |
| R45–R49 AppArmor, SELinux | R/E | N | Équivalents FreeBSD : Capsicum, jails (enclaves, ADR-0004), MAC |
| R50 Fichiers sensibles | I | A | `/root` 0700, `crontab` 0600, `doas.conf` 0600, `sysctl.conf` 0600, `cron.allow` = root |
| R51 Secrets dès l'installation | R | P | Clé d'hôte SSH ECDSA P-384 générée au premier démarrage de chaque instance (`cloison_sshhostkey`) ; clés d'hôte supprimées de l'image avec SSH (rôle `finalize`, ADR-0029) ; secrets générés (ADR-0026) |
| R52 Sockets et tubes nommés | I | C | Socket de l'API dans `system` (ADR-0025) |
| R53 Fichiers sans propriétaire | M | A | Contrôle bloquant |
| R54 Sticky bit | M | A | Contrôle bloquant |
| R55 Répertoires temporaires par utilisateur | I | N | Aucun utilisateur interactif non administrateur |
| R56 Éviter setuid/setgid | M | A | Bits retirés partout sauf `su`, `passwd`, `doas` ; contrôle bloquant |
| R57 Éviter setuid root | R | A | Idem R56 |
| R58 Paquets strictement nécessaires | M | A | Retrait des ensembles tests, lib32, débogage, du compilateur, des en-têtes et de at, bluetooth, lp, ppp, sendmail, bmake et yp (NIS, qui en dépend), ipf (filtre non utilisé, pf), examples : `/usr/share/mk/meta2deps.py` (python) et `/usr/share/examples/ipfilter/mkfilters` (perl) visaient un interpréteur absent (essai lab#10) (333 → 138 paquets installés sur le banc avant ces derniers retraits) |
| R59 Dépôts de confiance | M | A | Contrôle : dépôts signés (`signature_type: fingerprints`) |
| R60 Dépôts durcis | R | C | Dépôt CloisonOS (poudriere, Locked) |
| R61 Mises à jour régulières | M | C | Processus pkgbase et délai de correctif CVE |
| R62 Services non nécessaires | M | A | `sendmail` NONE, pas de vidage noyau (`dumpdev=NO`, voir R9), `/tmp` vidé au démarrage |
| R63 Fonctionnalités des services | I | P | sshd : pas de redirection ni de tunnel (`DisableForwarding`) |
| R64–R66 Privilèges et cloisonnement des services | R/E | C | Jails par enclave (ADR-0004), Capsicum |
| R67 PAM authentification distante | I | N | Pas d'annuaire distant via PAM ; SSO via l'API (ADR-0018) |
| R68 Mots de passe stockés | M | A | `sha512` (`login.conf`) ; argon2id pour les comptes de l'API (ADR-0018) |
| R69–R70 Bases utilisateur distantes | I | N | Idem R67 |
| R71 Journalisation | R | P | `syslogd -ss`, journaux lisibles par root seulement ; démons des jails journalisés par l'hôte, sans réseau (rôle `enclaves`) ; export distant à prévoir |
| R72 Journaux dédiés par service | R | C | Démons CloisonOS |
| R73 Journaliser l'activité (auditd) | R | A | Audit BSM natif : `auditd`, classes `lo,aa,ad,ex`, arguments journalisés |
| R74–R75 Messagerie locale | I | P | `sendmail` retiré ; `dma` sans écoute réseau ; alias à définir |
| R76–R77 Scellement et intégrité | E | C | Racine ZFS en lecture seule et `mtree` signé (Locked) |
| R78 Cloisonner les services réseau | R | A | Jails VNET `mgmt` et `edge`, hôte sans réseau (rôle `enclaves`, ADR-0025) |
| R79 Durcir les services exposés | I | A | **Aucun SSH dans l'image** : paquet retiré par le rôle `finalize` (ADR-0029). Sur le banc seulement : clé publique seule, populations (fédérés P-256, locaux P-384, services P-521 ou RSA 4096), pas d'Ed25519, clé d'hôte P-384 (ADR-0027) |
| R80 Surface d'attaque réseau | M | P | `syslogd` sans socket réseau ; aucun SSH dans l'image (ADR-0029) ; aucun port ouvert dans l'hôte, l'API n'est exposée que dans `mgmt` (rôle `enclaves`) ; sur le banc, sshd et le relais de l'API |
| Hors guide : swap chiffrée | — | A | Complément CloisonOS (build#35) : chaque swap de `fstab` passe par son périphérique `.eli`, attaché à chaque démarrage par `geli onetime` (clé aléatoire jamais écrite, perdue à l'arrêt), AES-256 en XTS, secteurs de 4 Kio ; contrôle bloquant (`fstab`, `geli list` : `ONETIME`, algorithme, longueur de clé). Voir ci-dessous |

## Points à valider

- **SSH** (ADR-0029) : aucun SSH dans l'image, retiré par le rôle `finalize`. Les tâches SSH
  de ce rôle et le rôle `ssh_totp` ne servent qu'au banc. La console exige mot de passe puis
  TOTP ou code de secours (rôle `totp`).
- **Ensembles pkgbase** : tous les métapaquets `FreeBSD-set-*` sont retirés, la base est
  gérée paquet par paquet. Un paquet ajouté à un ensemble par une future version ne sera pas
  installé automatiquement.
- **securelevel 1** : plus de `kldload` après le démarrage ; tout module (pf, mac_*) doit
  être chargé par `loader.conf` ou `rc.conf`. Seul un redémarrage abaisse le niveau.
- **Console** : root verrouillé et `insecure` ; le mode mono-utilisateur demande le mot de
  passe root, donc il est inaccessible. Brise-glace : comptes locaux avec mot de passe puis TOTP
  ou code de secours (rôle `totp`, ADR-0029) ; ouverture en Locked : question B27. Pour le banc,
  accès par SSH et `doas`.
- **Swap chiffrée** (build#35, arbitrage du 2026-12-27) : un instantané du disque emporte la
  swap, donc des pages de mémoire (clés, secrets, sessions). `geli onetime` (mécanisme natif de
  `swapon(8)` pour un périphérique `.eli` de `fstab`) tire une clé aléatoire à chaque démarrage,
  jamais écrite : rien de ce qui est écrit dans la swap n'est lisible après l'arrêt, ni dans un
  instantané. AES-256 en XTS (`keylen=256` ; `geli` prend 128 bits par défaut), comme le reste du
  projet. **Pas d'intégrité** (`aalgo`) : elle protège contre une modification de la swap pendant
  que l'instance tourne, ce que seul l'hyperviseur peut faire, et il lit et modifie déjà la mémoire ;
  elle ajouterait une allocation par écriture dans le chemin de pagination et réduirait la place
  utile. La swap de l'image exportée est une partition neuve, jamais écrite (rôle `finalize`).
- **Vidage noyau** : désactivé plutôt que chiffré. Un vidage contient toute la mémoire du
  noyau (clés de geli et de la swap comprises) ; le chiffrer (`dumpon -k`) demanderait une clé
  publique gérée par l'exploitant, et un pare-feu ne sert pas au débogage du noyau. L'image
  FreeBSD officielle a `dumpdev="AUTO"` (vidage en clair dans la swap) : remplacé par `NO`.
- **Compression et chiffrement** : les jeux de données de l'image sont en lz4 (rôle `finalize`).
  Le futur jeu de données chiffré par ZFS (ADR-0015) sera sans compression : compresser avant de
  chiffrer fait fuir la compressibilité du clair dans la taille des blocs chiffrés.


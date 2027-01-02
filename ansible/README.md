# Ansible : personnalisation de l'image CloisonOS Flex

Application à une VM FreeBSD (banc QEMU local, ADR-0025) :

1. `python_bootstrap` : installe Python temporairement (module `raw`).
2. Rôles de personnalisation : `rebranding` (chargeur, os-release, motd, bannières console et SSH, nom d'hôte par défaut `cloisonos`), puis `hardening` (BP-028 adapté à FreeBSD, matrice dans [roles/hardening/README.md](roles/hardening/README.md), swap chiffrée par clé éphémère et aucun vidage noyau sur disque), puis `dns` et `ntp` (DNS et heure, voir ci-dessous), puis `totp`, puis `console` (premier démarrage et compte initial, voir ci-dessous), puis `api` (API v0 minimale, voir ci-dessous), puis `init` (cloison-init, voir ci-dessous), puis `enclaves` (jails `mgmt` et `edge`, voir ci-dessous).
3. `finalize` : retire Python, puis `flua`, nuageinit et l'installateur (B7, voir ci-dessous), remet cloison-init à l'état initial, arrête l'API et efface l'autorité créée pendant la préparation (généralisation de la mini-PKI, voir ci-dessous), **bascule l'image sur les Enclaves** (voir « Enclaves »), nettoie, **contrôle bloquant** de l'absence d'interpréteur, sans aucune tolérance (module `raw`, sans Python), ni de script dont la première ligne en vise un (`#!`), puis **retire SSH** de l'image : paquet `FreeBSD-ssh` (serveur et client), clés d'hôte, configuration, `authorized_keys`, variables `sshd_*` ; contrôle bloquant de son absence (ADR-0029). Le banc garde sshd (`cloison_image_keep_sshd: true` dans `inventories/lab`). Pour l'image exportée, `finalize` la **généralise** enfin : état propre à la machine effacé ou régénéré au premier démarrage, compte de la construction retiré, contrôle bloquant, puis racine recopiée sur un disque neuf, seul exporté (voir « Généralisation de l'image exportée » ci-dessous). Le banc ne la fait pas (`cloison_image_generalize: false` dans `inventories/lab`).

```sh
ansible-galaxy collection install -r requirements.yml -p collections
ansible-playbook playbooks/flex.yml
```

Inventaire par défaut : `inventories/lab` (VM `flex0`, SSH `127.0.0.1:2222`, utilisateur `cloison`, élévation `doas`).

Construction de l'image exportée : `inventories/image` (lab#9, build#26), utilisé par `bin/build-image` du banc, jamais à la main sur `flex0`. VM neuve `img0`, port SSH lu dans `lab/vms/img0/ssh.port` (choisi par `bin/lab create`). Réglages du banc repris par un lien (`group_vars/all/banc.yml`), sauf `cloison_image_keep_sshd: false` (SSH retiré par `finalize`, la VM est ensuite arrêtée par ACPI), `cloison_image_generalize: true` (généralisation, voir ci-dessous), aucun nom propre au banc dans le certificat de l'API, et `cloison_version` lu dans `CLOISON_VERSION`. Voir « Image Flex de banc » dans le [README du dépôt](../README.md).

## Composants compilés (helpers C, démons Go)

L'appliance n'a pas de compilateur. Le playbook `helpers.yml` compile et teste sur la VM `build0` du banc :
- les helpers C du dépôt `helpers` (`pam_cloison_totp`, `pam_cloison_passphrase`, `cloison-totp`, `cloison-authd`, `cloison-pfd`) ;
- les binaires Go `cloison-apid`, `cloison-secretd`, `cloison-relayd`, `cloison-init`, `cloison-enclave` et `cloison-console` du dépôt `cloisonos` : dernier commit (`git archive`), chaîne `go127` installée sur le builder, `go vet` et tests, binaire statique. Les dépendances sont celles du répertoire `vendor/` du dépôt (`-mod=vendor`, `GOPROXY=off`) : le builder ne télécharge rien. Le playbook échoue si le module FIPS 140-3 n'est pas inscrit dans les binaires ; le contrôle vaut aussi pour `cloison-init`, qui ne chiffre rien mais appartient au même module Go ;
- une CLI `cloison` de test (étiquette `e2e`), dans `artifacts/essai/` : elle sert à l'essai des Enclaves et n'est jamais dans l'image.

Les binaires sont rapatriés dans `artifacts/` (non versionné), puis copiés par les rôles.

```sh
ansible-playbook playbooks/helpers.yml   # build0 : make, vecteurs RFC 6238, rapatriement dans artifacts/
ansible-playbook playbooks/flex.yml      # rôle totp : module PAM, cloison-totp, console ; ssh_totp sur le banc
```

Connexion console (rôle `totp`, ADR-0029) : comptes locaux uniquement, mot de passe puis code TOTP
ou code de secours. L'invite affiche l'heure UTC et l'état NTP.

Phrase de passe B29 **acceptée avec ou sans ses espaces** (ADR-0018, helpers#16) : le rôle `totp`
installe `pam_cloison_passphrase`, en tête des piles `login` et `cloison-api` (rôle `api`).
Ordre des modules `auth` : `pam_cloison_passphrase` (`optional`, ne décide jamais : retire les
espaces d'une saisie de forme exacte, 6 groupes de 5 lettres séparés par un espace simple),
`pam_unix` (`use_first_pass` : la phrase n'est jamais redemandée), puis `pam_cloison_totp`,
inchangé. Invite et ordre des invites inchangés pour l'opérateur. Contrôles bloquants : modules
présents (root, `0444`), modules `auth` de chaque pile exactement dans cet ordre.

Enrôlement d'un compte local : `doas cloison-totp enroll [-q] <utilisateur>` (graine, en QR code
texte avec `-q`, puis 10 codes de secours, affichés une seule fois) ; nouveau jeu :
`doas cloison-totp recovery <utilisateur>`.
L'automatisation (Ansible) utilise un compte de la population `cloison-service` (clé P-521, sans TOTP).

L'image n'a pas de SSH (ADR-0029) : le rôle `ssh_totp` (dépend de `totp`) ne sert qu'au banc.

## Premier démarrage sur la console (rôle `console`, cloisonos#17, B29)

Tant que le compte initial n'est pas créé, l'appliance est **non initialisée** : la console déroule le parcours de création du compte, et **l'API répond 503 `not_initialized`** à toute requête. Le compte initial n'est jamais créé par la préparation ni par cloud-init.

- **Consoles** : dans `/etc/ttys`, la commande de chaque console vidéo (`ttyv*`) et série (`ttyu*`) passe de `/usr/libexec/getty <type>` à `/usr/local/libexec/cloison-console getty <type>` ; type de terminal, état et drapeau `secure`/`insecure` (rôle `hardening`) ne changent pas. init relit `/etc/ttys` (`kill -HUP 1`). Choix plutôt qu'un script rc : la console reste gérée par init (relance à chaque fin de session, série et vidéo à la fois), le démarrage n'est pas bloqué, et `/etc/ttys` n'est jamais réécrit à l'exécution.
- **cloison-console** (`/usr/local/libexec`, dépôt cloisonos) : marqueur `/var/db/cloison-console/initialized` présent, il passe aussitôt la main à getty, et la console revient à la connexion normale (phrase de passe puis TOTP ou code de secours, rôle `totp`) ; absent, il déroule le parcours sur la console : phrase de passe générée (B29), compte créé par `pw`, enrôlement par `cloison-totp enroll -q` (QR code texte, base32, premier code, codes de secours), puis marqueur posé en dernier. Le compte initial a ce binaire pour shell : un premier menu, sans shell. Détail dans le README du dépôt cloisonos.
- **Comptes d'administration** (cloisonos#23) : l'entrée « Créer un compte d'administration » du menu relance `cloison-console admin` en root par doas. Le rôle pose la seule règle de la console, `permit nopass cloisonos as root cmd /usr/local/libexec/cloison-console args admin` (`cloison_console_doas_rule`), et la contrôle (syntaxe par `doas -C`, présente une fois, telle quelle) ; le menu étant le shell du compte initial, aucune autre commande n'atteint doas. Le compte créé est membre de `cloison-admin` seulement, sans shell.
- **Répertoire d'état** `/var/db/cloison-console` : root, `0755`, pour que `cloison-apid`, sans privilège, lise le marqueur (`0644`, aucun secret).
- **Contrôles bloquants** : le binaire démarre (`-version`) ; plus aucune console ne lance getty directement, `ttyv0` et `ttyu0` passent par `cloison-console`.
- **Préparation** : sans marqueur, l'API de la VM de préparation répond 503 ; les contrôles du rôle `api` (poignée de main TLS et chaîne) n'en dépendent pas. `finalize` efface le marqueur, le verrou et un parcours d'administration en cours, et refuse une image qui porterait un compte initial ou un compte d'administration (généralisation, ci-dessous) : chaque instance démarre non initialisée.
- **Remise usine** : effacer le marqueur, puis redémarrer ; le parcours retire d'abord le compte initial resté (graine, codes de secours, compte), puis recommence. Sur le banc : `doas rm /var/db/cloison-console/initialized && doas shutdown -r now`.

## API v0 minimale (rôle `api`, cloisonos#19)

- **`cloison-authd`** (root) : vérifie phrase de passe et second facteur par la pile PAM `cloison-api` (`pam_cloison_passphrase`, `pam_unix` puis `pam_cloison_totp`). Socket `/var/run/cloison/authd.sock`, `0660`, réservé à l'utilisateur de l'API.
- **`cloison-apid`** : sous l'utilisateur `cloisonapi` (uid 600, sans shell), par `daemon -u`. Il refuse de tourner en root et refuse de démarrer sans module FIPS 140-3. Socket `/var/run/cloison/api/api.sock`, dans son propre répertoire, seul monté dans `mgmt`. Flavor lue dans `/etc/cloison/flavor` (`-flavor`), pour l'afficher seulement. Aucun secret durable : sa clé TLS ne vit qu'en mémoire.
- **`cloison-secretd`** (cloisonos#9, `tasks/secretd.yml`) : seul détenteur du cache scellé, de la KEK et des clés de la mini-PKI (ADR-0015, ADR-0026). Utilisateur `cloisonsecret` (uid 603, sans shell ni autre groupe). Il démarre en root (`daemon` sans `-u`) pour verrouiller la mémoire des clés, réservée à root par le rôle `hardening` (`security.bsd.unprivileged_mlock=0`), et poser son socket ; il passe ensuite de lui-même sous `cloisonsecret`, puis en mode capacité (Capsicum), avant de lire un secret.
  - **Socket** `/var/run/cloison/secretd.sock`, `root:cloisonapi`, `0660` ; le démon vérifie en plus l'uid de l'appelant auprès du noyau.
  - **`/var/db/cloison-secretd`** (`0700`) : cache scellé (`seal/`) et racine publique (`root.crt`), celle que la console affiche.
  - **`/var/db/cloison-secretd-key`** (`0700`) : clé locale de la KEK (Flex seulement), sur un dataset à elle seule, `<pool>/cloison-secretd-key` (`exec=off`, `setuid=off`, `devices=off`, `atime=off`), hors de l'environnement de démarrage. Le script rc refuse de démarrer si ce dataset n'est pas monté.
  - **Limites** (`cloison_secretd_limits`, limits(1)) : 64 Kio de mémoire verrouillée, aucun vidage mémoire.
  - **Contrôles bloquants** : identités réelle, effective et sauvée, mode capacité, droits du socket, clé locale sur son dataset, répertoire de l'API réduit à `root.crt` et `network.json`, droits de ce répertoire et de celui de son socket.
- **Certificat de l'API** : `cloison-apid` tire sa clé en mémoire et demande son certificat à `cloison-secretd`, à chaque démarrage et avant l'échéance. Son répertoire d'état `/var/db/cloison-api` (`-data`, `0700`, à `cloisonapi`) ne porte que la racine publique `root.crt` et, dès la première modification, la configuration réseau `network.json` (alias, cases des interfaces), que l'API écrit seule et que relit `cloison-enclave`. **L'empreinte affichée dans `/var/log/messages` (par `cloison-secretd`) est celle de la racine de l'appliance**, que la CLI épingle. Le rôle retire de ce répertoire tout secret d'une préparation antérieure (`api.crt`, `api.key`, `seal`, `seal-local`).
- **Noms du certificat** (`-hosts` de `cloison-secretd` : l'API ne choisit pas les siens) : le nom d'hôte, plus `cloison_api_cert_hosts`. Le démon y ajoute les adresses d'administration de `mgmt`, lues dans l'état des Enclaves à son démarrage : la CLI vérifie ainsi le certificat sur l'adresse d'administration, sans autre nom de serveur. Si l'adresse change, le relevé des Enclaves (cron, chaque minute) redémarre `cloison-secretd`, l'API et le relais.
- **Route d'état** (`GET /api/v0/status`, publique, A38.2, cloisonos#57) : deux réglages de l'exploitant dans `rc.conf`, valeurs fermées. `cloison_apid_status_unhealthy_code` : `503` (défaut) ou `200`, code d'un état `unhealthy` (démon local, résolveur ou heure, arrêté depuis 2 min ; une panne extérieure n'en est pas un). `cloison_apid_status_public` : `true` (défaut) ou `false`, qui répond `204` sans corps à toute requête non authentifiée. Toute autre valeur empêche le démarrage de l'API. Leurs défauts viennent de `cloison_api_status_unhealthy_code` et `cloison_api_status_public`. L'UUID SMBIOS de la machine virtuelle, rendu après authentification, est relevé par le script rc (`-vm-uuid`) : `kenv` est fermé à `cloisonapi`.
- **Groupe `cloison-admin`** (gid 601) : seuls ses membres sont admis à l'API. Le compte initial n'en est jamais membre (ADR-0018).
- **Scripts rc** : `cloison_authd` et `cloison_secretd`, puis `cloison_apid`, puis `cloison_relayd`, supervisés par `daemon(8)` et redémarrés en cas d'arrêt. Ils recréent leurs répertoires de `/var/run` à chaque démarrage. Journal d'audit dans `/var/log/auth.log`.
- **`cloison-relayd`** (relais L4, cloisonos#20) : TCP 443 des adresses de `mgmt` comprises dans les plages compilées (ADR-0032). Il démarre en root dans l'hôte, entre dans la jail `mgmt` (`-jail mgmt`) pour ouvrir le port, puis passe sous `cloisonrelay` (uid 602) et en mode capacité ; son binaire n'est pas dans la jail. Sur le banc, sans Enclaves, il écoute dans l'hôte (`cloison_relayd_listen="-interface vtnet1"`, d'après `cloison_mgmt_interface`). Il transmet vers le socket de l'API, précédé d'un en-tête PROXY v2, sans déchiffrer. Le socket de l'API appartient au groupe `cloisonrelay` : seul le relais peut s'y connecter. `cloisonapi` est membre de ce groupe pour pouvoir y rattacher son socket. L'inverse, mettre le relais dans le groupe `cloisonapi`, lui ouvrirait aussi le socket de `cloison-authd`.
- Sur le banc : `curl -k https://127.0.0.1:8443/api/v0/status` depuis le poste, après un redémarrage de la VM (`finalize` arrête l'API). QEMU redirige vers le 443 de flex0, et l'API voit l'origine 10.0.3.2. L'inventaire du banc ajoute `127.0.0.1` aux noms du certificat (`cloison_api_cert_hosts`), puisque le poste joint l'API par cette redirection ; avec la racine (`/var/db/cloison-api/root.crt`, à copier depuis la VM), `curl --cacert root.crt https://127.0.0.1:8443/api/v0/status` vérifie alors la chaîne et le nom.

## Généralisation de la mini-PKI (rôle `finalize`)

L'autorité de l'appliance est propre à chaque instance : `cloison-secretd` la crée à son premier démarrage (racine, intermédiaires, clé locale du cache scellé). Celle que la préparation crée ne doit pas partir dans l'image, sinon toutes les instances auraient la même racine et la même clé.

- **Ordre**, dans une passe de `flex.yml` :
  1. le rôle `api` démarre `cloison-secretd`, qui crée une autorité ; l'essai des Enclaves (rôle `enclaves`) vérifie le certificat pour l'adresse de `mgmt` ;
  2. `finalize`, dernier rôle, **arrête l'API et `cloison-secretd`**, puis efface le contenu de leurs répertoires d'état (`cloison_api_state_dirs` : `/var/db/cloison-secretd`, `/var/db/cloison-secretd-key`, `/var/db/cloison-api`, et `/var/db/cloison/api`, défaut du binaire) : cache scellé, clé locale de la KEK, racine publique, configuration réseau. Les répertoires et le dataset de la clé restent, vides, avec leurs droits ;
  3. rien ne les relance ensuite : l'effacement a donc lieu après son dernier démarrage de la préparation ;
  4. **contrôle bloquant**, en fin de rôle : ni `cloison-apid` ni `cloison-secretd` ne tourne, leurs répertoires d'état sont vides, dataset de la clé compris, et aucun fichier d'autorité (`cloison_pki_state_names`) ne subsiste sous `cloison_pki_search_dirs`.
- **Au premier démarrage de l'instance**, `cloison-secretd` crée une nouvelle autorité. L'empreinte de sa racine est dans `/var/log/messages` ; c'est elle que la CLI épingle.
- **Sur le banc** : après une passe de `flex.yml`, l'API de la VM est arrêtée jusqu'au redémarrage suivant, et chaque passe suivie d'un redémarrage donne une nouvelle racine. Une racine épinglée ou copiée (`root.crt`) est alors à reprendre.
- Aucun des deux démons n'écrit d'état ailleurs : `-root-cert`, qui déplacerait la racine publique, n'est pas passé par le script rc.

## Généralisation de l'image exportée (rôle `finalize`, build#25)

Tout ce qui est propre à la machine de construction (`img0`) est **effacé**, ou **régénéré au premier démarrage de l'instance**. Sinon, toutes les instances partageraient hostid, GUID du pool, graine d'entropie, journaux et compte de la construction. Le disque exporté est enfin un disque neuf, où seule la racine généralisée est recopiée (voir « Disque de l'image »).

- **Réglage** : `cloison_image_generalize`, vrai par défaut (côté sûr : l'image), remis à vrai par `inventories/image`, faux dans `inventories/lab`, sinon `flex0` perdrait son compte d'automatisation. Refusé avec `cloison_image_keep_sshd: true`. Compte retiré : `cloison_build_user` (défaut `ansible_user`).
- **Effacé** (`tasks/generalize.yml`, avant le retrait de SSH) :
  - `/etc/hostid`, `/etc/machine-id` ;
  - graines d'entropie : `/boot/entropy`, `/entropy`, `/var/db/entropy-file`, `/var/db/entropy/*` ;
  - baux DHCP (`/var/db/dhclient.leases.*`) ;
  - journaux : fichiers de `/var/log`, `/var/mail`, `/var/account` vidés (droits conservés), archives de newsyslog et états de periodic (`*.today`) retirés ; `/var/run/dmesg.boot` ; piste d'audit (`/var/audit`, auditd arrêté) ;
  - historiques et cache de root, `/tmp`, `/var/tmp`, `/var/crash` (sauf `minfree`), `/var/backups` (periodic), `/var/db/freebsd-update`, `/var/cache/pkg`, `/var/spool/clientmqueue` ;
  - enrôlements TOTP (`/var/db/cloison/totp`), marqueur d'initialisation et verrou de la console (`/var/db/cloison-console`, l'instance crée son compte initial sur la console) ; clés de contrôle d'unbound s'il y en avait (le rôle `dns` n'en crée pas) ; UUID et état des Enclaves, configuration réseau (`network.json`, `network-last.json`), ancres DNSSEC tenues à jour par unbound ;
  - nom de la VM de construction dans `rc.conf` et `/etc/hosts` ; le nom de l'instance vient de son datasource (cloison-init), à défaut `cloisonos` (cloison-init, cloisonos#49, et `rc.conf` posé par `rebranding` à la place de `freebsd`, nom de l'image officielle) ;
  - `firstboot_pkg_upgrade_*` de `rc.conf` (image FreeBSD officielle) : sinon la sentinelle ci-dessous relancerait au premier démarrage une mise à jour des paquets de la base par le réseau, qui changerait l'image validée.
  - Déjà effacés plus haut dans `finalize` : état de nuageinit et de cloison-init, autorité de la mini-PKI et certificat de l'API, clés d'hôte et configuration SSH.
- **Régénéré au premier démarrage**, déclenché par la sentinelle `/firstboot` de `rc(8)` : les scripts marqués `firstboot` ne s'exécutent qu'en sa présence, puis `/etc/rc` la retire.
  - **hostid, hostuuid, machine-id** : `rc.d/hostid` puis `hostid_save` de la base, faute de `/etc/hostid`. Source : l'UUID SMBIOS fourni par l'hyperviseur s'il est valable (unique par instance chez un fournisseur), sinon `uuidgen -r`. Sur le banc QEMU, sans `-uuid`, l'UUID SMBIOS est refusé et le tirage est aléatoire.
  - **GUID du pool** : `rc.d/zpoolreguid` de la base (`zpool reguid`, `zpool_reguid` dans `rc.conf`, déjà posé par l'image FreeBSD officielle et contrôlé). Choisi plutôt que cloison-init : c'est le mécanisme prévu par FreeBSD pour ses images, il tourne avant le montage des systèmes de fichiers, sans dépendre du datasource, et ne demande aucun code nouveau dans un composant Go.
  - **Graine d'entropie** : `cloison_firstboot` (voir ci-dessous), puis `rc.d/random`, qui écrit `/entropy` et `/boot/entropy` depuis le générateur du noyau. Au premier démarrage, ce générateur n'a reçu aucune graine partagée : il est amorcé par la graine UEFI que passe le chargeur (`entropy_efi_seed`, protocole `EFI_RNG` du micrologiciel), RDRAND/RDSEED du processeur et virtio-rng quand l'hyperviseur les fournit. `/dev/random` bloque tant que le noyau n'est pas amorcé.
- **Ce qui s'écrit à l'arrêt** : la graine d'entropie (`rc.d/random`) et l'enregistrement d'arrêt de `utx` sont écrits par le dernier arrêt de la construction, après la fin de SSH. Ils sont **coupés pour ce dernier arrêt seulement** : `/etc/rc.conf.d/random` (`entropy_file`, `entropy_boot_file` à `NO`) et `/etc/rc.conf.d/utx` (`utx_enable=NO`), marqués. Au premier démarrage, `cloison_firstboot` (`/usr/local/etc/rc.d`, mot-clé `firstboot`, avant `random`, `utx` et `netif`) retire ces deux fichiers, reconnus à leur marque, et les baux DHCP par précaution. syslogd, auditd et cron (pour `save-entropy`) sont arrêtés jusqu'à l'arrêt, comme les démons de `mgmt` depuis l'essai des Enclaves : plus rien n'est écrit dans les journaux ni dans la piste d'audit. La comptabilité des sessions (`utx.log`, `utx.lastlogin`, `utx.active`), où chaque session SSH de la construction écrit jusqu'à la déconnexion de la dernière, est remplacée en toute fin par des liens vers `/dev/null` (ZFS ne prend pas le drapeau `uchg`) ; `cloison_firstboot` remet des fichiers vides avant `utx`. Choix plutôt qu'un nettoyage hors ligne de l'image : celui-ci demanderait d'importer le pool ZFS de l'image sur le poste (ZFS et privilèges, absents de WSL) ou dans une autre VM, sous un autre nom, pour y effacer ce qu'a écrit l'arrêt.
- **Compte de la construction** (`tasks/build_account.yml`), en toute fin, après le retrait de SSH, dans une seule tâche (plus rien ne peut être lancé ensuite, ni par SSH ni par doas) : règle doas, `pw userdel -r` (groupe, répertoire, courrier, crontab, appartenance à `wheel` et `cloison-service`), fichiers laissés à son uid.
- **Disque de l'image** (build#33, build#34), dernière étape, après le contrôle final : la racine généralisée est **recopiée sur un disque neuf**, seul exporté (`templates/image-disk.sh.j2`). `bin/build-image` attache ce disque à `img0` dès sa création (`vms/img0/image.qcow2`, numéro de série `cloison-image`, `cloison_image_disk_serial`), vide et de la même taille. Dans la dernière tâche : nom d'hôte `cloisonos` et hostid 0 (l'étiquette du pool et son historique les enregistrent), cache des pools retiré (`/etc/zfs/zpool.cache`, qui nomme `img0`), table GPT recréée à l'identique (`gpart backup | gpart restore -l` : mêmes types, débuts, tailles et étiquettes, nouveaux GUID), code de démarrage BIOS posé (`pmbr`, `gptzfsboot`), partition EFI reformatée (FAT32, même nom de volume, nouveau numéro de volume) et recopiée, partition `config-drive` recopiée telle quelle, swap neuve jamais écrite ; puis nouveau pool sous le nom du pool racine (`zpool create -t`, nom temporaire `cloison-image` pendant la recopie), mêmes fonctionnalités et même `ashift`, `zfs send -R` d'un instantané de la racine, `zfs receive -F -u -o compression=lz4` (voir « Compression »), instantanés retirés, propriétés de la racine reprises, `bootfs`, contrôle bloquant, `zpool export`. Le disque de la construction (`disk.qcow2`) n'est pas exporté.
- **Pourquoi** : sur le disque de la construction, ni le TRIM, ni `zpool initialize`, ni un fichier de zéros saturant le pool n'effaçaient tout. Le TRIM seul laissait des en-têtes de clés privées OpenSSH, le seed du banc et la règle doas (QEMU ne libère que des clusters qcow2 entiers de 64 Kio, `zpool trim` saute les plages de moins de 32 Kio) ; `zpool initialize` laissait tout `auth.log` ; avec le fichier de zéros en plus, deux fragments de `/var/log/messages` du premier démarrage d'`img0` restaient (build#33). **Origine de ces deux fragments** (`zdb -mmmm` sur une copie de l'image exportée, VM jetable) : deux versions successives du fichier, écrites en clair (l'image FreeBSD officielle a `compression=off` sur tous ses jeux de données), dans deux segments libres de 16 Kio du metaslab 6, libérés aux txg 52 et 144 du premier démarrage et jamais réalloués ensuite (aucune allocation dans le space map, ni dans les space maps de journal). L'allocateur ne les a pas pris pour le fichier de zéros (enregistrements de 1 Mio, et la réserve du pool, 1/32, reste libre), et `zpool initialize` ne les a pas écrits, comme pour `auth.log`. Plutôt que de poursuivre segment par segment, le disque exporté ne reçoit plus que les blocs vivants : son espace libre n'a jamais rien contenu, et ses identifiants sont neufs. La recopie remplace la mise à zéro et le TRIM du disque de la construction.
- **Contrôle bloquant** (`templates/generalize-check.sh.j2`, module `raw`) : après l'effacement, puis à nouveau en toute fin avec le compte. Liste explicite : chemins et motifs absents, répertoires sans fichier, journaux vides et sans archive, syslogd, auditd, cron et les démons de `mgmt` arrêtés, nom de la VM de construction absent des fichiers texte de `/etc`, `/usr/local/etc`, `/boot/loader.conf`, `/var/db` et `/root`, sentinelle, script et arrêts coupés en place, `zpool_reguid` sur le pool racine, aucun instantané ZFS, aucun compte initial, aucun compte d'administration (commentaire du parcours, membre de `cloison-admin` en groupe supplémentaire ou principal) ; puis compte, groupe, appartenances, règle doas, répertoire, courrier, crontab, fichiers à son uid absents, swap inactive, comptabilité des sessions liée à `/dev/null`, cache des pools absent. **Disque de l'image** : mêmes jeux de données et propriétés que la racine, aucun instantané, GUID du disque GPT, des partitions, du pool, du vdev et de chaque jeu de données différents de ceux du disque de la construction, chargeur, noyau, sentinelle et script du premier démarrage présents, ni cache des pools ni compte de la construction ; étiquette du pool au journal (`zroot`, exporté, nom d'hôte `cloisonos`, sans hostid).
- **Identifiants** (build#34) :
  - **propres à chaque image** (recopie) : GUID du disque GPT et des partitions, GUID du vdev et des jeux de données, numéro de volume de la partition EFI. Avant, ils étaient ceux de l'image FreeBSD officielle, communs à toute VM qui en est issue ;
  - **propre à chaque instance** : GUID du pool (`zpoolreguid`, premier démarrage), en plus de hostid, machine-id, graines, autorité de l'API ;
  - **impossible par instance** : les GUID GPT, du vdev et des jeux de données ne se changent pas sur une racine en service. `gpart` n'a pas de commande pour changer le GUID d'une partition ou du disque, et recréer la table sous le pool monté couperait son vdev ; `zpool reguid` ne change que le GUID du pool, pas celui du vdev ; le GUID d'un jeu de données ne change qu'à une réception (`zfs receive`). Les rendre propres à chaque instance demanderait de recopier toute la racine au premier démarrage, depuis un système en mémoire : hors de portée de l'image. Ils identifient une construction de l'image, pas une instance ni la machine de construction ;
  - **historique du pool** (`zpool history`) : il ne s'efface pas, mais le pool est neuf : il ne contient que la recopie (création du pool, réception, retrait des instantanés, `bootfs`, export), sans nom de machine (`zpool history -l` : `on cloisonos:freebsd` ; `freebsd` n'est pas un nom d'hôte mais la « zone » que le module ZFS de FreeBSD inscrit pour le système hôte, constante, comme `linux` sous Linux), puis les commandes de l'instance (`zpool online -e` de growfs, `zpool reguid`) ;
  - **date du TRIM** : aucun TRIM n'est fait sur le disque de l'image (`zpool status -t` : `untrimmed`) ;
  - **hostid dans l'étiquette du pool** : absent, et impossible à y inscrire sans `multihost`. Vérifié sur une VM jetable (image officielle) : `rc.d/zpoolreguid` passe déjà après `rc.d/hostid` (rcorder : `hostid` au rang 7, `zpoolreguid` au rang 28), et l'étiquette récrite par le reguid porte le nom d'hôte mais pas le hostid ; au deuxième démarrage, hostid chargé par le chargeur (`hostuuid_load`) avant l'import, un nouveau `zpool reguid` ne l'inscrit pas non plus, ni après un changement de `kern.hostid` à chaud. Un pool créé ou importé par `zpool` garde, lui, son hostid à chaque réécriture : seul le pool racine, importé par le noyau, ne l'inscrit pas. `zpool set multihost=on` l'inscrit, mais `multihost` sur le pool racine bloquerait le premier démarrage (pool importé avant que le hostid existe) et toute instance dont le hostid change ; remis à `off`, le hostid disparaît de nouveau de l'étiquette. Comportement de FreeBSD pour tout pool racine ZFS, l'image officielle comprise ; sans `multihost`, le hostid de l'étiquette ne sert qu'à l'avertissement de `zpool import` sur un autre système. Rien n'est changé ;
  - les GUID GPT sont des UUID version 1 (FreeBSD) : ils portent l'heure de la recopie, comme ceux de l'image officielle portaient celle de sa construction.

- **Compression** (décision du porteur du 2026-12-27) : **lz4 sur tous les jeux de données de l'image**. L'image officielle a `compression=off` partout ; la recopie pose `compression=lz4` sur la racine du pool, héritée par tous les jeux de données reçus, et les données, envoyées non compressées, sont réécrites compressées. Contrôle bloquant : `compression=lz4` sur chaque jeu de données et taux de compression de la racine supérieur à 1 ; espace utilisé avant et après au journal de construction. **Exception** : le futur jeu de données des données, chiffré par ZFS (ADR-0015), sera **sans compression**. Compresser avant de chiffrer fait fuir la compressibilité du clair dans la taille des blocs chiffrés : un observateur du disque, ou d'un instantané, apprend quelque chose du contenu (attaques de type CRIME ou BREACH quand une partie du clair est choisie). Ce jeu de données n'existe pas encore ; il devra poser `compression=off` explicitement, puisqu'il hériterait sinon de lz4.
- **Restes inertes** (règle générale, décision du porteur du 2026-12-27) : tout reste inerte de la préparation ou de l'image officielle est retiré, avec son contrôle bloquant (`cloison_generalize_inert_paths`) : catalogues des dépôts pkg (`/var/db/pkg/repos`, retéléchargés par `pkg update` ; la base installée reste et `pkg` reste utilisable, contrôlé), arbre d'`etcupdate` (`/var/db/etcupdate`, copies de `/etc` de l'image officielle, `rc.d/nuageinit` compris). Les scripts visant un interpréteur absent sont retirés avec leurs paquets (`hardening`, R58).

### Limites connues, à reprendre dans la base de connaissances publique

- **Plusieurs instances dérivées de la même image** : elles partagent les GUID du disque GPT et de ses partitions, du vdev ZFS et des jeux de données, ainsi que le numéro de volume de la partition EFI. Ces identifiants sont propres à chaque construction de l'image, pas à chaque instance. Sur une racine en service, ils ne peuvent pas être changés : `gpart` ne modifie aucun GUID, `zpool reguid` ne change que celui du pool, et un jeu de données ne change de GUID qu'à une réception. **Seul le GUID du pool est propre à chaque instance** (`zpoolreguid`, premier démarrage), comme hostid, machine-id, graines d'entropie et autorité de l'API. Décision du porteur du 2026-12-27 : ce cas n'est pas traité par l'image ; l'utilisateur qui a besoin d'identifiants distincts construit ou recopie ses instances séparément.

## Initialisation de l'instance (rôle `init`, cloisonos#8)

`cloison-init` remplace nuageinit : agent Go, sans interpréteur (ADR-0014). Le détail du comportement est dans le README du dépôt `cloisonos`.

- **Démarrage initial seulement** : cloison-init n'intervient qu'au premier démarrage de l'appliance. Une fois l'initialisation faite (`/var/db/cloison-init/state.json`), il ne rejoue rien, même si le seed change : un autre `instance-id` donne une alerte (`instance.ignored`) et rien n'est appliqué. Le seul rejeu est la réinitialisation demandée depuis la console (retour usine, disques effacés).
- **Binaire** : `/usr/local/sbin/cloison-init`, en `0555`. Il se relance lui-même sous `nobody`, en mode capacité, pour analyser le datasource hors de root ; hors de ce cas, il refuse de tourner sans être root.
- **Scripts rc** (`cloison_init_enable=YES`) :
  - `cloison_init` : étape locale, après `FILESYSTEMS` et `devmatch`, **avant `hostname` et `netif`**. Elle lit le datasource sans réseau (NoCloud `cidata` ou ConfigDrive `config-2`), rattache les interfaces aux Enclaves, puis écrit `/etc/rc.conf.d/network`, `routing` et `hostname`, que les scripts suivants lisent.
  - `cloison_init_final` : étape finale, après `LOGIN` et `syslogd`. Elle rejoue le journal d'audit vers syslog (`/var/log/auth.log`), exécute `runcmd` et présente à l'API la déclaration `cloison:` en attente.
  - Un refus n'arrête pas le démarrage : ce qui est refusé n'est pas configuré, et la console reste le recours.
- **Flavor** : une seule source, `/etc/cloison/flavor` (`0444`, root), une ligne, `Flex` ou `Locked`, d'après `cloison_flavor`. **Le rôle `rebranding` le pose, en premier** : `cloison-apid` (rôle `api`) et cloison-init le lisent tous deux, et les rôles `api` et `init` contrôlent sa présence avant de démarrer quoi que ce soit. Fichier absent, mal formé ou modifiable par un autre que root : Locked. cloison-init n'accepte `bootcmd`, `runcmd` et `write_files` qu'en Flex.
- **Réseau** : dans l'image, `cloison-init -enclaves local` ne donne aucun réseau à l'hôte ; l'adressage va dans `interfaces.json`, que `cloison-enclave` applique dans les jails. Sans datasource ni configuration réseau : rang 0 → `edge`, rang 1 → `mgmt` (une seule interface : `mgmt`), DHCP IPv4. Sans Enclaves (banc, préparation), cloison-init écrit comme avant le réseau de l'hôte dans `rc.conf.d`. `ifconfig_DEFAULT` (DHCP sur toute interface, hérité de l'image FreeBSD) est retiré de `rc.conf`.
- **Baux DHCP** : dans les jails, `cloison-enclave` donne à dhclient son propre script, qui refuse sur `mgmt` un bail hors des plages d'administration (ADR-0025 § 2, B13). Dans l'hôte, `/etc/dhclient-enter-hooks` refuse tout bail et désactive l'interface quand les Enclaves sont activées ; sans elles, il appelle `cloison-init lease-check`.
- **État** : `/var/db/cloison-init` (`0700`, root). `interfaces.json` donne l'attribution des interfaces aux Enclaves et la route par défaut de chaque Enclave, que lit `cloison-enclave` ; `enclave-ids.json`, leurs UUID ; `network-last.json`, la dernière configuration réseau valide ; la console pourra le réécrire pour réattribuer les interfaces. `cloison-pending.json` garde la déclaration `cloison:` validée, en attente de l'API.
- **Contrôles du rôle** : le fichier de flavor est posé, le binaire répond, l'ordre de démarrage est le bon (`rcorder`).

**L'image part sans état** : `finalize` efface ce que cloison-init a écrit pendant la préparation (fichiers de `/var/db/cloison-init`, `/etc/rc.conf.d/network`, `routing` et `hostname`). L'image s'initialise ainsi à son premier démarrage, avec le datasource de l'instance, et non avec celui du banc. Le réseau en place n'est pas coupé ; il est récrit au démarrage suivant.

Sur le banc, le seed NoCloud de la VM (`lab/vms/<vm>/seed/`) sert d'abord à nuageinit, sur l'image FreeBSD officielle, puis à cloison-init au premier redémarrage après `finalize`. cloison-init refuse alors `users` et `ssh_pwauth` du seed, ce qui est attendu : le compte du banc existe déjà. Pour essayer un autre seed sur une VM déjà initialisée, il faut d'abord la remettre à l'état initial, ce que fait `finalize` à chaque passe de `flex.yml` ; à la main, pour cloison-init seul : `doas rm /var/db/cloison-init/state.json`, puis `bin/lab seed <vm>` et un redémarrage.

## Retrait de flua, de nuageinit et de l'installateur (rôle `finalize`, B7)

- nuageinit et l'interpréteur Lua de la base (`flua`) ne servent qu'à la préparation, sur l'image FreeBSD officielle. `finalize` retire les paquets `FreeBSD-nuageinit`, `FreeBSD-bsdinstall` et `FreeBSD-flua` (`cloison_flua_packages`), les variables `nuageinit_*` de `rc.conf`, puis le cache et le journal de nuageinit, qui gardent `user-data`.
- Le retrait est refusé si `cloison-init` n'est pas installé : l'image ne traiterait plus cloud-init.
- **Contrôle bloquant** : aucun des fichiers de `cloison_flua_forbidden_paths` ne subsiste, aucun des paquets n'est installé. `cloison_tolerated_interpreters` est vide : le contrôle « aucun interpréteur » ne tolère plus rien.
- Le Lua du chargeur de démarrage (`/boot/lua`), exécuté avant le noyau, est hors règle (ADR-0012).
- **Rejouer la personnalisation sur un banc déjà finalisé** : `rebranding` valide les fichiers Lua du chargeur avec `flua`. Quand `flua` n'est plus là, ils sont posés sans cette validation, et le rôle le signale.

## Enclaves (rôle `enclaves`, ADR-0025, build#27, build#15)

`cloison-enclave` (dépôt cloisonos) crée au démarrage, avant tout réseau, les jails VNET `mgmt` et `edge` et y déplace les interfaces. L'hôte (`system`) ne garde que `lo0` : ni adresse, ni port ouvert, ni résolveur.

- **Ordre rc** : `cloison_init`, `cloison_enclave` (avant `netif`), puis, après devd et syslogd, `cloison_unbound`, `cloison_ntp`, `cloison_dnsrelay`, `cloison_pfd`, enfin `cloison_secretd`, `cloison_apid`, `cloison_relayd`, `cloison_watch`. Contrôlé par `rcorder`.

  | Service | Dans `mgmt` | Identité |
  |---|---|---|
  | `cloison_unbound` | `local-unbound`, 127.0.0.1:53 | root pour le port, puis `unbound` |
  | `cloison_ntp` | `ntp-daemon` | `ntpd` dès le lancement ; le socket de devd est exposé avant chaque démarrage (`/usr/local/libexec/cloison-ntp`) |
  | `cloison_dnsrelay` | `cloison-relayd -dns-listen`, socket `/var/run/cloison/dns.sock` de l'hôte (`root:cloisonapi`, `0660`) | `cloisonrelay`, mode capacité |
  | `cloison_relayd` | `cloison-relayd`, TCP 443 | `cloisonrelay`, mode capacité |

- **`cloison-pfd`** (dépôt helpers, ADR-0034, ADR-0037) : applique à chaud, dans le pf d'`edge`, les règles des tunnels et les classes d'adresses que lui envoie l'API, et coupe les connexions refusées. Il tourne en root dans l'hôte, seul composant privilégié de cette voie, sous `daemon(8)`, qui le relance. Socket `/var/run/cloison/pfd.sock`, `root:cloisonapi`, `0660` ; il vérifie en plus auprès du noyau que l'appelant est `cloisonapi`. Sans lui, la configuration est enregistrée, l'API le dit et réessaie, et le relevé des Enclaves pose le filtrage sans couper les connexions.
- **Alias et cases** : `cloison-enclave` publie la configuration en vigueur et les règles dans `/var/run/cloison/enclaves/network.json` (`root:cloisonapi`, `0640`), que lit l'API ; l'API enregistre les changements dans `/var/db/cloison-api/network.json`.
- **Refaire les Enclaves** : `service cloison_enclave restart` arrête ces services, défait et recrée les jails, puis les relance. `status`, `refresh` et `rules` (règles pf) complètent.
- **Relevé** : `/etc/cron.d/cloison-enclave` lance `cloison_enclave refresh` chaque minute (état, dhclient arrêté, services relancés si l'adresse d'administration change). Sans effet tant que `cloison_enclave_enable` n'est pas `YES`.
- **Application immédiate** : `cloison_watch` (`cloison-enclave watch`, root dans l'hôte, sous `daemon(8)`) surveille le répertoire de `/var/db/cloison-api/network.json`, sans lire ce fichier, et lance ce même relevé dès que l'API l'a remplacé. Arrêté, le relevé de chaque minute applique les changements.
- **Échec** : tout est défait, l'administration reste fermée, la console affiche la cause ; les services de `mgmt` ne démarrent pas.
- **Journaux** : les démons des jails écrivent sur leur sortie, que `daemon(8)`, dans l'hôte, envoie à syslogd (`/var/log/daemon.log`, étiquettes `cloison-unbound` et `cloison-ntp`). Les relais ouvrent leur journal d'audit avant d'entrer dans la jail. Aucun socket de journal n'est exposé aux jails, aucun réseau n'est ouvert.
- **Fichiers écrits par une jail** : aucun processus de l'hôte ne les lit. Les fichiers pid sont ceux de `daemon(8)`, dans l'hôte. Seule exception, le socket d'observation du démon de temps, que l'API joint : `cloison-enclave` monte `/var/run/cloison/ntp` en tmpfs `nosymfollow` (contrôlé), aucun script rc n'y touche.
- **Racines** (`/usr/local/share/cloison/enclaves/{mgmt,edge}`, montées en lecture seule) : copies faites par `/usr/local/libexec/cloison-enclave-roots build` à partir d'une **liste fermée** (`cloison_enclaves_files_*`) et des bibliothèques de ces exécutables. Ni drapeau `schg` (il interdirait de les refaire à `securelevel` 1 ; la lecture seule du montage protège déjà la jail), ni setuid, ni fichier inscriptible, ni exécutable hors liste, ni lien sortant : contrôle bloquant. `pwd.db` est créé de zéro : comptes utiles seulement, sans condensat.
- **Mises à jour de paquets** : les racines sont des copies, une mise à jour de l'hôte ne les atteint donc pas. `cloison-enclave-roots check` les refait à part et compare : il échoue si un fichier de l'hôte a changé. Après une mise à jour, `cloison-enclave-roots build` les refait, soit dans l'environnement de démarrage mis à jour (`chroot`), avant le redémarrage, soit Enclaves arrêtées ; il refuse d'agir quand elles sont montées. Le futur mécanisme de mise à jour devra l'appeler.
- **`mac_cloisonpf`** : quatre garanties, sans réglage. **Le réseau d'une jail est piloté par l'hôte seul** : pf, interfaces, adresses, routes, voisins et sysctl d'une jail demandent l'identité d'audit 64001, que l'hôte pose avant l'entrée dans la jail. **pf voit ce qu'IPsec a déchiffré** : `filtertunnel` (IPv4 et IPv6) vaut 1 dans chaque pile réseau, et ne change pas ; `if_enc` n'est pas livré. **Un paquet déchiffré doit être couvert par la politique de sa SA** (RFC 4301, 5.2), sinon il est jeté et compté (`net.inet.ipsec.cloison_spcheck_dropped`) ; seules les SA de reqid 8192 à 16383, réservées aux interfaces `ipsec(4)`, se passent de politique. **La mémoire réservée d'une jail (`swapuse`) est comptée exactement** : la part propre à un processus est remise à zéro à sa fin et à son entrée dans une jail ; `kern.racct.enable` à 0, rien n'est fait. Le module charge `ipsec` et ne se décharge pas. Compilé par `helpers.yml` avec les sources officielles du noyau (empreinte du MANIFEST), posé dans `/boot/modules` (`root`, `0555`). Contrôles bloquants : noyau de l'image identique à celui du builder, aucune Enclave sans le module, pf et interfaces ouverts à l'hôte et refusés à la jail, `filtertunnel` à 1 et non modifiable, aucun compte d'uid 64001.
- **Dépannage dans une Enclave** : une commande qui change son réseau se lance depuis l'hôte par `setaudit -U -a 64001 ifconfig -j <enclave> …` (de même `route -j` et `sysctl -j` ; `arp` et `ndp` par `jexec`). Les lectures n'ont besoin de rien.
- **Modules** : `pf`, `if_epair`, `nullfs`, `mac_ntpd` et `mac_cloisonpf` par `loader.conf` (`securelevel` 1) ; `tmpfs` est dans le noyau GENERIC (contrôlé).
- **Ressources bornées** : `cloison-enclave` pose un plafond sur les ressources de chaque Enclave (dépôt cloisonos) et n'en crée aucune si le noyau ne les compte pas. `kern.racct.enable="1"` est donc dans `loader.conf`, seul endroit où il est lu. Pour que l'essai ci-dessous se fasse dans les mêmes conditions que l'image, sans exception dans le produit, `flex.yml` pose ce réglage avant tout rôle, puis redémarre une fois la VM de préparation. Le banc sans Enclaves ne redémarre pas. Ressources réseau bornées par service : scripts rc des relais (`cloison_relay_sbsize`), `login.conf` de `mgmt` pour le résolveur et le démon de temps (`cloison_enclaves_sbsize`).
- **Préparation** : la VM garde son réseau et SSH dans l'hôte. Rien n'est activé avant la **bascule**, faite par `finalize` (`tasks/enclaves.yml`), qui n'écrit que `rc.conf`, `resolv.conf` et `resolvconf.conf` : elle prend effet au premier démarrage de l'image.
- **Essai pendant la préparation** (`cloison_enclaves_trial_interface`, `vtnet0` dans `inventories/image`) : les Enclaves sont créées par les mêmes scripts, l'interface libre donnée à `mgmt`, puis tout est défait. Contrôles bloquants : jails et racines en lecture seule, quatre plafonds de ressources par Enclave, ressources réseau bornées par service, compte de la mémoire réservée d'`edge` exact après le passage d'un processus, `/var/run/cloison/ntp` en `nosymfollow`, aucun processus root dans `mgmt` hors `dhclient`, aucun processus dans `edge`, écoutes exactes, résolveur par le relais, certificat de l'API pour l'adresse de `mgmt`, `cloison-pfd` (droits du socket, règles chargées puis vidées dans `edge` pour l'API, refus de tout autre appelant, relance après un arrêt brutal), alias et règles lus par la CLI avec un compte d'essai et son second facteur, retirés aussitôt, journaux dans le syslog de l'hôte, rien qui reste ensuite. DNS over TLS et NTS vers l'extérieur sont relevés sans bloquer.
- **Contrôles bloquants de la bascule** : racines à jour après tous les retraits, modules, comptage des ressources, aucun port ouvert dans l'hôte hors sshd (retiré ensuite), ni jail, ni montage, ni UUID, ni configuration réseau, et une interface rendue à l'hôte que ni `netif`, ni `dhclient` ne réactivent.
- **Banc** (`cloison_enclaves_enable: false`) : `flex0` reste sans Enclaves, qui prendraient l'interface de SSH ; il n'a donc ni résolveur ni démon de temps de la plateforme. Une VM préparée par une version antérieure est à recréer.

## DNS de la plateforme (rôle `dns`, ADR-0031)

- **local-unbound** de la base (`FreeBSD-local-unbound`, unbound 1.26), dans la jail `mgmt`, en
  **DNS over TLS seulement** vers `cloison_dns_dot_resolvers` (FDN : `ns0.fdn.fr`, `ns1.fdn.fr`,
  en IPv4 et IPv6), avec vérification du certificat sur le nom (`adresse@853#nom`).
  `forward-first: no` : sans résolveur DoT joignable, la réponse est SERVFAIL, jamais une requête
  en clair. pf n'autorise que ces adresses, compilées dans `cloison-enclave`.
- **Validation DNSSEC locale** : le modèle des ancres de la racine (KSK-2017, KSK-2024) est dans la
  racine de `mgmt`, en lecture seule (`/etc/unbound/root.key`). Au premier démarrage, `unbound` le
  copie depuis la jail dans `/var/db/unbound` (`/var/db/cloison-unbound/data` dans l'hôte), puis
  tient sa copie à jour (RFC 5011). L'hôte ne lit et n'écrit jamais dans ce répertoire.
- Le rôle ne pose que des fichiers, repris dans la racine de `mgmt`
  (`/usr/local/etc/cloison/enclaves/mgmt`) ; la configuration est validée par
  `local-unbound-checkconf`. Aucun canal de contrôle d'unbound n'est ouvert.
- `system` n'a pas de résolveur (`resolv.conf` vide) : l'API passe par le relais DNS. Pendant la
  préparation, la VM garde les résolveurs de son réseau.

## Heure (rôle `ntp`, ADR-0030)

- **ntpd-rs**, dans la jail `mgmt`, **NTS obligatoire** : le gabarit ne produit que des sources
  `mode = "nts"` ; serveurs par défaut `cloison_ntp_nts_servers` (`ntp1` à
  `ntp6.rdem-systems.com`, blocs 45.13.156.0/29 et 2a00:6420:ffff:ffff::/125, seules destinations
  autorisées en sortie), au moins `cloison_ntp_minimum_agreeing_sources` (3) sources concordantes
  avant tout réglage.
- Les adresses des serveurs NTS (`cloison_ntp_nts_static_addresses`) sont inscrites dans le
  `/etc/hosts` de `mgmt` : l'heure ne dépend pas du DNS au démarrage (ADR-0031). Le certificat
  NTS-KE reste vérifié sur le nom.
- Le `ntpd` de la base (paquet `FreeBSD-ntp`, sans NTS) est retiré, avec ses variables rc.
- `mac_ntpd` est chargé par `loader.conf` (le `securelevel 1` interdit `kldload` après le
  démarrage) : le démon tourne sous l'utilisateur `ntpd`, pas root.
- La configuration est validée par `ntp-ctl validate` avant d'être posée. La console et la route
  d'état donnent l'état de synchronisation. Le script rc du paquet (`ntp_daemon`, mot-clé
  `nojail`) reste désactivé : `cloison_ntp` le remplace.

## Écran de démarrage

Rôle `rebranding`, variable `cloison_bootsplash` (activé par défaut) :

- chargeur : nom CloisonOS au-dessus du menu, pictogramme du kit à droite ;
- démarrage : console du noyau muette (`boot_mute`), logo et barre de progression dessinés
  sur le port série et la console graphique, puis écran final (état, nom d'hôte, adresses)
  au-dessus de l'invite de connexion ;
- accroche sans modifier la base FreeBSD : `/etc/rc.conf.d/rc_trace`, lu par `rc_trace()`
  de `rc.subr` avant chaque script rc, et `run_rc_scripts_final()` appelée par `/etc/rc` ;
- diagnostic : sortie des scripts rc dans `/var/log/boot.log` (après le montage des systèmes
  de fichiers), messages du noyau dans `/var/run/dmesg.boot` ; « Boot Options » du menu,
  démarrage verbeux ou mono-utilisateur : messages affichés, pas d'écran de démarrage
  (`/boot/lua/local.lua`).

## Contrôles (CI)

La CI (`.github/workflows/ci.yml`) exécute, à chaque PR et sur `main` :

```sh
python -m pip install -r requirements-ci.txt
yamllint --strict .
ansible-playbook --syntax-check playbooks/flex.yml
ansible-lint            # profil production, voir .ansible-lint
```

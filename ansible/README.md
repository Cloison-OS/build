# Ansible : personnalisation de l'image CloisonOS Flex

Application à une VM FreeBSD (banc QEMU local, ADR-0025) :

1. `python_bootstrap` : installe Python temporairement (module `raw`).
2. Rôles de personnalisation : `rebranding` (chargeur, os-release, motd, bannières console et SSH), puis `hardening` (BP-028 adapté à FreeBSD, matrice dans [roles/hardening/README.md](roles/hardening/README.md)), puis `dns` et `ntp` (DNS et heure, voir ci-dessous), puis `totp`, puis `api` (API v0 minimale, voir ci-dessous), puis `init` (cloison-init, voir ci-dessous).
3. `finalize` : retire Python, puis `flua`, nuageinit et l'installateur (B7, voir ci-dessous), nettoie, **contrôle bloquant** de l'absence d'interpréteur, sans aucune tolérance (module `raw`, sans Python), puis **retire SSH** de l'image : paquet `FreeBSD-ssh` (serveur et client), clés d'hôte, configuration, `authorized_keys`, variables `sshd_*` ; contrôle bloquant de son absence (ADR-0029). Le banc garde sshd (`cloison_image_keep_sshd: true` dans `inventories/lab`).

```sh
ansible-galaxy collection install -r requirements.yml -p collections
ansible-playbook playbooks/flex.yml
```

Inventaire par défaut : `inventories/lab` (VM `flex0`, SSH `127.0.0.1:2222`, utilisateur `cloison`, élévation `doas`).

## Composants compilés (helpers C, démons Go)

L'appliance n'a pas de compilateur. Le playbook `helpers.yml` compile et teste sur la VM `build0` du banc :
- les helpers C du dépôt `helpers` (`pam_cloison_totp`, `cloison-totp`, `cloison-authd`) ;
- les binaires Go `cloison-apid`, `cloison-relayd` et `cloison-init` du dépôt `cloisonos` : dernier commit (`git archive`), chaîne `go127` installée sur le builder, `go vet` et tests, binaire statique. Les dépendances sont celles du répertoire `vendor/` du dépôt (`-mod=vendor`, `GOPROXY=off`) : le builder ne télécharge rien. Le playbook échoue si le module FIPS 140-3 n'est pas inscrit dans les binaires ; le contrôle vaut aussi pour `cloison-init`, qui ne chiffre rien mais appartient au même module Go.

Les binaires sont rapatriés dans `artifacts/` (non versionné), puis copiés par les rôles.

```sh
ansible-playbook playbooks/helpers.yml   # build0 : make, vecteurs RFC 6238, rapatriement dans artifacts/
ansible-playbook playbooks/flex.yml      # rôle totp : module PAM, cloison-totp, console ; ssh_totp sur le banc
```

Connexion console (rôle `totp`, ADR-0029) : comptes locaux uniquement, mot de passe puis code TOTP
ou code de secours. L'invite affiche l'heure UTC et l'état NTP.

Enrôlement d'un compte local : `doas cloison-totp enroll <utilisateur>` (graine puis 10 codes de
secours, affichés une seule fois) ; nouveau jeu : `doas cloison-totp recovery <utilisateur>`.
L'automatisation (Ansible) utilise un compte de la population `cloison-service` (clé P-521, sans TOTP).

L'image n'a pas de SSH (ADR-0029) : le rôle `ssh_totp` (dépend de `totp`) ne sert qu'au banc.

## API v0 minimale (rôle `api`, cloisonos#19)

- **`cloison-authd`** (root) : vérifie phrase de passe et second facteur par la pile PAM `cloison-api` (`pam_unix` puis `pam_cloison_totp`). Socket `/var/run/cloison/authd.sock`, `0660`, réservé à l'utilisateur de l'API.
- **`cloison-apid`** : sous l'utilisateur `cloisonapi` (uid 600, sans shell), par `daemon -u`. Il refuse de tourner en root et refuse de démarrer sans module FIPS 140-3. Socket `/var/run/cloison/api/api.sock`, dans son propre répertoire, seul monté dans `mgmt` à terme. Certificat provisoire et clé dans `/var/db/cloison-api` (`0700`), générés au premier démarrage ; l'empreinte est dans `/var/log/messages`.
- **Groupe `cloison-admin`** (gid 601) : seuls ses membres sont admis à l'API. Le compte initial n'en est jamais membre (ADR-0018).
- **Scripts rc** : `cloison_authd`, puis `cloison_apid`, puis `cloison_relayd`, supervisés par `daemon(8)` et redémarrés en cas d'arrêt. Ils recréent leurs répertoires de `/var/run` à chaque démarrage. Journal d'audit dans `/var/log/auth.log`.
- **`cloison-relayd`** (relais L4, cloisonos#20) : TCP 443 de l'interface d'administration (`cloison_mgmt_interface`, `vtnet1` sur le banc), seulement sur ses adresses des plages compilées (ADR-0032). Il démarre en root pour ouvrir le port, puis passe sous `cloisonrelay` (uid 602). Il transmet vers le socket de l'API, précédé d'un en-tête PROXY v2, sans déchiffrer. Le socket de l'API appartient au groupe `cloisonrelay` : seul le relais peut s'y connecter. `cloisonapi` est membre de ce groupe pour pouvoir y rattacher son socket. L'inverse, mettre le relais dans le groupe `cloisonapi`, lui ouvrirait aussi le socket de `cloison-authd`.
- Sur le banc : `curl -k https://127.0.0.1:8443/v0/status` depuis le poste. QEMU redirige vers le 443 de flex0, et l'API voit l'origine 10.0.3.2.

## Initialisation de l'instance (rôle `init`, cloisonos#8)

`cloison-init` remplace nuageinit : agent Go, sans interpréteur (ADR-0014). Le détail du comportement est dans le README du dépôt `cloisonos`.

- **Binaire** : `/usr/local/sbin/cloison-init`, en `0555`. Il se relance lui-même sous `nobody`, en mode capacité, pour analyser le datasource hors de root ; hors de ce cas, il refuse de tourner sans être root.
- **Scripts rc** (`cloison_init_enable=YES`) :
  - `cloison_init` : étape locale, après `FILESYSTEMS` et `devmatch`, **avant `hostname` et `netif`**. Elle lit le datasource sans réseau (NoCloud `cidata` ou ConfigDrive `config-2`), rattache les interfaces aux Enclaves, puis écrit `/etc/rc.conf.d/network`, `routing` et `hostname`, que les scripts suivants lisent.
  - `cloison_init_final` : étape finale, après `LOGIN` et `syslogd`. Elle rejoue le journal d'audit vers syslog (`/var/log/auth.log`), exécute `runcmd` et présente à l'API la déclaration `cloison:` en attente.
  - Un refus n'arrête pas le démarrage : ce qui est refusé n'est pas configuré, et la console reste le recours.
- **Flavor** : `/etc/cloison/flavor` (`0444`, root), une ligne, `Flex` ou `Locked`, d'après `cloison_flavor`. cloison-init n'accepte `bootcmd`, `runcmd` et `write_files` qu'en Flex. Fichier absent, mal formé ou modifiable par un autre que root : Locked.
- **Réseau** : `ifconfig_DEFAULT` (DHCP sur toute interface, hérité de l'image FreeBSD) est retiré de `rc.conf`. Seul cloison-init configure le réseau de l'hôte ; une interface qu'il ne rattache à aucune Enclave reste inactive. Sans datasource ni configuration réseau : rang 0 → `edge`, rang 1 → `mgmt`, DHCP IPv4 sur les deux.
- **Baux DHCP** : `/etc/dhclient-enter-hooks` appelle `cloison-init lease-check`. Sur l'interface d'administration (`mgmt`), un bail hors des plages privées est refusé et l'adresse n'est pas configurée (ADR-0025 § 2, B13).
- **État** : `/var/db/cloison-init` (`0700`, root). `interfaces.json` donne l'attribution des interfaces aux Enclaves, que le jalon Enclaves lira ; `cloison-pending.json` garde la déclaration `cloison:` validée, en attente de l'API.
- **Contrôles du rôle** : le binaire répond, l'ordre de démarrage est le bon (`rcorder`), la flavor posée est celle de l'inventaire.
- **Étape intermédiaire** : `cloison_mgmt_interface` (rôle `api`) reste fixé dans l'inventaire ; il se lira dans `interfaces.json` avec les Enclaves.

Sur le banc, le seed NoCloud de la VM (`lab/vms/<vm>/seed/`) sert d'abord à nuageinit, sur l'image FreeBSD officielle, puis à cloison-init dès le premier redémarrage après la personnalisation. cloison-init refuse alors `users` et `ssh_pwauth` du seed, ce qui est attendu : le compte du banc existe déjà. Pour essayer une autre configuration : modifier le seed, lui donner un nouvel `instance-id`, `bin/lab seed <vm>`, puis redémarrer la VM.

## Retrait de flua, de nuageinit et de l'installateur (rôle `finalize`, B7)

- nuageinit et l'interpréteur Lua de la base (`flua`) ne servent qu'à la préparation, sur l'image FreeBSD officielle. `finalize` retire les paquets `FreeBSD-nuageinit`, `FreeBSD-bsdinstall` et `FreeBSD-flua` (`cloison_flua_packages`), les variables `nuageinit_*` de `rc.conf`, puis le cache et le journal de nuageinit, qui gardent `user-data`.
- Le retrait est refusé si `cloison-init` n'est pas installé : l'image ne traiterait plus cloud-init.
- **Contrôle bloquant** : aucun des fichiers de `cloison_flua_forbidden_paths` ne subsiste, aucun des paquets n'est installé. `cloison_tolerated_interpreters` est vide : le contrôle « aucun interpréteur » ne tolère plus rien.
- Le Lua du chargeur de démarrage (`/boot/lua`), exécuté avant le noyau, est hors règle (ADR-0012).
- **Rejouer la personnalisation sur un banc déjà finalisé** : `rebranding` valide les fichiers Lua du chargeur avec `flua`. Quand `flua` n'est plus là, ils sont posés sans cette validation, et le rôle le signale.

## DNS de la plateforme (rôle `dns`, ADR-0031)

- **local-unbound** de la base (`FreeBSD-local-unbound`, unbound 1.26), en **DNS over TLS
  seulement** vers `cloison_dns_dot_resolvers` (FDN : `ns0.fdn.fr`, `ns1.fdn.fr`, en IPv4 et
  IPv6), avec vérification du certificat sur le nom (`adresse@853#nom`). `forward-first: no` :
  sans résolveur DoT joignable, la réponse est SERVFAIL, jamais une requête en clair.
- **Validation DNSSEC locale** : ancres de la racine (KSK-2017, KSK-2024) posées une seule
  fois dans `/var/unbound/root.key`, puis tenues à jour par unbound (RFC 5011). Le script rc ne
  va donc jamais chercher l'ancre en clair.
- `resolv.conf` ne pointe que sur `127.0.0.1` et `::1`. `resolvconf=NO` empêche DHCP et les
  annonces IPv6 de le réécrire.
- Configuration écrite par le rôle, pas par `local-unbound-setup`, qui reprendrait les
  résolveurs du DHCP. Validation par `local-unbound-checkconf` avant pose ; état :
  `doas service local_unbound status`.
- Étape intermédiaire : sur l'hôte tant que les Enclaves n'existent pas ; cible `mgmt`
  (ADR-0031).

## Heure (rôle `ntp`, ADR-0030)

- **ntpd-rs**, **NTS obligatoire** : le gabarit ne produit que des sources `mode = "nts"` ;
  serveurs par défaut `cloison_ntp_nts_servers` (`ntp1` à `ntp6.rdem-systems.com`, blocs
  45.13.156.0/29 et 2a00:6420:ffff:ffff::/125, seules destinations autorisées par défaut
  en sortie), au moins
  `cloison_ntp_minimum_agreeing_sources` (3) sources concordantes avant tout réglage.
- Les adresses des serveurs NTS (`cloison_ntp_nts_static_addresses`) sont inscrites dans
  `/etc/hosts` : l'heure ne dépend pas du DNS au démarrage (ADR-0031). Le certificat NTS-KE
  reste vérifié sur le nom.
- Le `ntpd` de la base (paquet `FreeBSD-ntp`, sans NTS) est retiré, avec ses variables rc.
- `mac_ntpd` est chargé par `loader.conf` (le `securelevel 1` interdit `kldload` après le
  démarrage) : le démon tourne sous l'utilisateur `ntpd`, pas root.
- La configuration est validée par `ntp-ctl validate` avant d'être posée ; état :
  `doas ntp-ctl status`. La console affiche l'état de synchronisation du noyau, que ntpd-rs
  met à jour (vérifié sur le banc).
- Étape intermédiaire : le démon tourne sur l'hôte tant que les Enclaves n'existent pas dans
  l'image ; la cible est l'Enclave `mgmt` avec un lien inter-Enclave vers `edge` (ADR-0030).
  Le script rc du paquet porte le mot-clé `nojail` : à adapter pour la jail.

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

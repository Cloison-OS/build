# Ansible : personnalisation de l'image CloisonOS Flex

Application à une VM FreeBSD (banc QEMU local, ADR-0025) :

1. `python_bootstrap` : installe Python temporairement (module `raw`).
2. Rôles de personnalisation : `rebranding` (chargeur, os-release, motd, bannières console et SSH), puis `hardening` (BP-028 adapté à FreeBSD, matrice dans [roles/hardening/README.md](roles/hardening/README.md)), puis `dns` et `ntp` (DNS et heure, voir ci-dessous), puis `totp`.
3. `finalize` : retire Python, nettoie, **contrôle bloquant** de l'absence d'interpréteur (module `raw`, sans Python), puis **retire SSH** de l'image : paquet `FreeBSD-ssh` (serveur et client), clés d'hôte, configuration, `authorized_keys`, variables `sshd_*` ; contrôle bloquant de son absence (ADR-0029). Le banc garde sshd (`cloison_image_keep_sshd: true` dans `inventories/lab`).

```sh
ansible-galaxy collection install -r requirements.yml -p collections
ansible-playbook playbooks/flex.yml
```

Inventaire par défaut : `inventories/lab` (VM `flex0`, SSH `127.0.0.1:2222`, utilisateur `cloison`, élévation `doas`).

## Helpers compilés (TOTP)

L'appliance n'a pas de compilateur : les helpers C du dépôt `helpers` sont compilés et testés
sur la VM `build0` du banc, puis copiés par les rôles.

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

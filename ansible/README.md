# Ansible : personnalisation de l'image CloisonOS Flex

Application à une VM FreeBSD (banc QEMU local, ADR-0025) :

1. `python_bootstrap` : installe Python temporairement (module `raw`).
2. Rôles de personnalisation : `rebranding` (chargeur, os-release, motd, bannières console et SSH), puis `hardening` (BP-028 adapté à FreeBSD, matrice dans [roles/hardening/README.md](roles/hardening/README.md)).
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

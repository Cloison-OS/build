# Ansible : personnalisation de l'image CloisonOS Flex

Application à une VM FreeBSD (banc QEMU local, ADR-0025) :

1. `python_bootstrap` : installe Python temporairement (module `raw`).
2. Rôles de personnalisation : `rebranding` (chargeur, os-release, motd, bannières console et SSH), puis `hardening` (BP-028 adapté à FreeBSD, matrice dans [roles/hardening/README.md](roles/hardening/README.md)).
3. `finalize` : retire Python, nettoie, puis **contrôle bloquant** de l'absence d'interpréteur (module `raw`, sans Python).

```sh
ansible-galaxy collection install -r requirements.yml -p collections
ansible-playbook playbooks/flex.yml
```

Inventaire par défaut : `inventories/lab` (VM `flex0`, SSH `127.0.0.1:2222`, utilisateur `cloison`, élévation `doas`).

## Contrôles (CI)

La CI (`.github/workflows/ci.yml`) exécute, à chaque PR et sur `main` :

```sh
python -m pip install -r requirements-ci.txt
yamllint --strict .
ansible-playbook --syntax-check playbooks/flex.yml
ansible-lint            # profil production, voir .ansible-lint
```

# build

Construction de l'image : poudriere, src.conf (WITHOUT_*), noyau, patchset minimal Locked, flavors Flex et Locked, datasets ZFS, image immuable, contrôle « aucun interpréteur ».

- **Phase** : maintenant (squelette)
- **Contenu** : poudriere/, src.conf.d/, kernel/, patches/locked/, ports/ (overlay des paquets cloison), ci/ (build FreeBSD en VM), sbom/.

## État

Phase de conception : pas encore de code. Les décisions d'architecture sont consignées sous forme d'ADR.

## Licence

À définir avant le premier code publié.
